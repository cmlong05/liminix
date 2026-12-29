(local { : system : assoc : split : dup : table= : dig : append-path } (require :anoia))
(local svc (require :anoia.svc))
(local ll (require :lualinux))
(local fs (require :anoia.fs))
(import-macros { :  define-tests : expect : expect= } :anoia.assert)

(fn parse-args [args]
  (match args
    ["-n" & rest] (assoc (parse-args rest)
                         :notify true)
    ["-d" path & rest] (assoc (parse-args rest)
                              :out-path path)
    [watched-service path] { : watched-service
                             : path }))

(fn valid-username? [username]
  (and (= (type username) :string)
       (not= username ".")
       (not= username "..")
       (not= (string.sub username 1 1) ".")
       (not= (string.match username "^[%w_][%w_.-]*$") nil)))

(fn classify-keys [keys]
  (if (not= (type keys) :table)
      :invalid
      (= (next keys) nil)
      :delete
      (let [valid (accumulate [ok true
                               _ v (pairs keys)
                               &until (not ok)]
                    (and (= (type v) :string) (> (# v) 0)))]
        (if valid :valid :invalid))))

(fn effective-tree [old-tree new-tree]
  (let [effective {}]
    (each [username value (pairs new-tree)]
      (let [old (. old-tree username)]
        (if (not (valid-username? username))
            (when old (tset effective username old))
            (case (classify-keys value)
              :valid (tset effective username value)
              :delete nil
              :invalid (when old (tset effective username old))))))
    effective))

(fn temp-path [dir username]
  (append-path dir (.. ".tmp." username ".new")))

(fn delete-user [dir username]
  (let [p (append-path dir username)
        ty (fs.file-type p)]
    (if (= ty nil)
        true
        (if (not= ty :file)
            (do
              (io.stderr:write (.. "watch-ssh-keys: cannot remove " p ": not a regular file\n"))
              false)
            (let [(ok err) (os.remove p)]
              (if ok
                  true
                  (if (= nil (fs.file-type p))
                      true
                      (do
                        (io.stderr:write (.. "watch-ssh-keys: cannot remove " p ": " (tostring err) "\n"))
                        false))))))))

(fn write-user [dir username pubkeys]
  (let [final (append-path dir username)
        tmp (temp-path dir username)]
    (let [(ok err)
          (pcall
           (fn []
             (let [f (assert (io.open tmp :w) (.. "cannot open " tmp))]
               (var body-ok true)
               (var body-err nil)
               (each [_ k (pairs pubkeys)]
                 (when body-ok
                   (let [(w werr) (f:write k "\n")]
                     (when (not w)
                       (set body-ok false)
                       (set body-err (tostring werr))))))
               (when body-ok
                 (let [(fl ferr) (f:flush)]
                   (when (not fl)
                     (set body-ok false)
                     (set body-err (tostring ferr)))))
               (let [(cok cerr) (f:close)]
                 (when (and body-ok (not cok))
                   (set body-ok false)
                   (set body-err (tostring cerr))))
               (when (not body-ok)
                 (error (or body-err "write failed"))))
             (let [(cok cerr) (ll.chmod tmp 384)]
               (when (not cok)
                 (error (.. "chmod " tmp " failed: errno " (tostring cerr)))))
             (let [(rok rerr) (os.rename tmp final)]
               (when (not rok)
                 (error (.. "rename " tmp " failed: " (tostring rerr)))))))]
      (if ok
          true
          (do
            (os.remove tmp)
            (io.stderr:write (.. "watch-ssh-keys: cannot write " final ": " (tostring err) "\n"))
            false)))))

(fn write-changes [path old-tree new-tree]
  (let [effective (effective-tree old-tree new-tree)]
    (if (table= old-tree effective)
        (values old-tree true)
        (do
          (io.stderr:write "new ssh keys\n")
          (var writes-ok true)
          (each [username pubkeys (pairs effective)]
            (when (not (write-user path username pubkeys))
              (set writes-ok false)))
          (if (not writes-ok)
              (values old-tree false)
              (let []
                (var deletes-ok true)
                (each [username _ (pairs old-tree)]
                  (when (= nil (. effective username))
                    (when (not (delete-user path username))
                      (set deletes-ok false))))
                (if deletes-ok
                    (values effective true)
                    (values old-tree false))))))))

(fn resolve-output [output path]
  (if (= output nil)
      (values nil false "watch-ssh-keys: service output unavailable")
      (not= (type output) :table)
      (values nil false "watch-ssh-keys: service output is not a table")
      (let [segments []]
        (each [part (string.gmatch path "([^/]+)")]
          (table.insert segments part))
        (var node output)
        (var missing false)
        (var invalid false)
        (for [i 1 (# segments)]
          (when (not (or missing invalid))
            (if (= (type node) :table)
                (let [child (. node (. segments i))]
                  (if (= child nil)
                      (set missing true)
                      (set node child)))
                (set invalid true))))
        (if missing
            (values {} true nil)
            invalid
            (values nil false (.. "watch-ssh-keys: output " path " is not a table"))
            (= (type node) :table)
            (values node true nil)
            (values nil false (.. "watch-ssh-keys: output " path " is not a table"))))))

(fn sync-output [out-path old-tree output path]
  (let [(target ok reason) (resolve-output output path)]
    (if (not ok)
        (do
          (io.stderr:write (.. reason "\n"))
          (values old-tree false))
        (write-changes out-path old-tree target))))

(fn list-names [dir]
  (let [(dh errno) (ll.opendir dir)]
    (when (not dh)
      (error (.. "cannot open " dir ": errno " (tostring errno))))
    (let [names []]
      (var running true)
      (while running
        (let [(name err) (ll.readdir dh)]
          (if name
              (when (not (or (= name ".") (= name "..")))
                (table.insert names name))
              (if (= err 0)
                  (set running false)
                  (do
                    (ll.closedir dh)
                    (error (.. "cannot read " dir ": errno " (tostring err))))))))
      (let [(ok errno) (ll.closedir dh)]
        (when (not ok)
          (error (.. "cannot close " dir ": errno " (tostring errno)))))
      names)))

(fn parse-keys [content]
  (let [keys {}]
    (var i 0)
    (each [line (string.gmatch content "([^\n]+)")]
      (set i (+ i 1))
      (tset keys (tostring i) line))
    keys))

(fn read-baseline [dir]
  (let [tree {}]
    (each [_ name (ipairs (list-names dir))]
      (when (not= (string.sub name 1 1) ".")
        (let [p (append-path dir name)]
          (when (= (fs.file-type p) :file)
            (let [f (io.open p :r)]
              (when f
                (let [content (or (f:read "*a") "")]
                  (f:close)
                  (tset tree name (parse-keys content)))))))))
    tree))

(fn write-ready-to [path]
  (let [(pc-ok result)
        (pcall
         (fn []
           (let [(f ferr) (io.open path :w)]
             (if (not f)
                 false
                 (do
                   (var ok true)
                   (var err nil)
                   (let [(wok werr) (f:write "ready\n")]
                     (when (not wok)
                       (set ok false)
                       (set err werr)))
                   (when ok
                     (let [(flok flerr) (f:flush)]
                       (when (not flok)
                         (set ok false)
                         (set err flerr))))
                   (let [(cok cerr) (f:close)]
                     (when (not cok)
                       (when ok
                         (set err cerr))
                       (set ok false)))
                   (when (not ok)
                     (io.stderr:write (.. "watch-ssh-keys: cannot write ready: "
                                          (tostring err) "\n")))
                   ok)))))]
    (if pc-ok
        (= result true)
        (do
          (io.stderr:write (.. "watch-ssh-keys: cannot write ready: "
                               (tostring result) "\n"))
          false))))

(fn write-ready []
  (write-ready-to "/proc/self/fd/10"))

(fn make-ready-notifier [notify? emit]
  (var sent false)
  (fn []
    (when (and notify? (not sent))
      (when (emit)
        (set sent true)))))

(define-tests
  (local { : file-exists? } (require :anoia))
  (print "running tests")
  (fn temp-dir []
    (let [p (assert (io.popen "mktemp -d" :r))
          d (string.gsub (: p :read "l") "%s+$" "")]
      (: p :close)
      d))
  (fn write-file [path content]
    (let [f (assert (io.open path :w))]
      (f:write content)
      (f:close)))
  (fn read-file [path]
    (let [f (assert (io.open path :r))
          s (f:read "*a")]
      (f:close)
      s))
  (fn exists? [path]
    (= (fs.file-type path) :file))
  (fn cleanup [d]
    (os.execute (.. "rm -rf " d)))

  (expect (valid-username? "root"))
  (expect (valid-username? "dan-1.x"))
  (expect (not (valid-username? ".")))
  (expect (not (valid-username? "..")))
  (expect (not (valid-username? ".tmp")))
  (expect (not (valid-username? "a/b")))
  (expect (not (valid-username? "")))

  (let [parsed (parse-args ["-n" "-d" "/keys" "svc" "path"])]
    (expect= parsed.notify true)
    (expect= parsed.out-path "/keys")
    (expect= parsed.watched-service "svc")
    (expect= parsed.path "path"))

  (let [tree { "dan" [ "f1" "f2" ]
               "root" [ "f1" ] }
        out-dir (temp-dir)]
    (write-changes out-dir tree tree)
    (expect (not (file-exists? (.. out-dir "/dan"))))
    (write-changes out-dir tree (assoc (dup tree) "geoffrey" [ "rr" ]))
    (expect (file-exists? (.. out-dir "/dan")))
    (expect= (read-file (.. out-dir "/geoffrey")) "rr\n")
    (write-changes out-dir (assoc (dup tree) "geoffrey" [ "rr" ]) tree)
    (expect (not (file-exists? (.. out-dir "/geoffrey"))))
    (write-changes out-dir tree {})
    (expect (not (exists? (.. out-dir "/dan"))))
    (expect (not (exists? (.. out-dir "/root"))))
    (cleanup out-dir))

  (let [d (temp-dir)
        a { "1" "a" }
        b { "1" "b" }]
    (write-changes d {} { "a" a "b" b })
    (expect (exists? (.. d "/a")))
    (expect (exists? (.. d "/b")))
    (write-changes d { "a" a "b" b } { "a" a })
    (expect (exists? (.. d "/a")))
    (expect (not (exists? (.. d "/b"))))
    (cleanup d))

  (let [d (temp-dir)
        tree (write-changes d {} { "root" { "1" "key" } })]
    (expect (exists? (.. d "/root")))
    (write-changes d tree { "root" [] })
    (expect (not (exists? (.. d "/root"))))
    (expect= (fs.file-type (.. d "/root")) nil)
    (cleanup d))

  (let [d (temp-dir)
        path "ssh/authorizedKeys"]
    (let [(tree ok) (write-changes d {} { "root" { "1" "key" } })]
      (expect ok)
      (let [(next-tree synced) (sync-output d tree nil path)]
        (expect (not synced))
        (expect (table= next-tree tree))
        (expect= (read-file (.. d "/root")) "key\n"))
      (let [(next-tree synced) (sync-output d tree { "other" "x" } path)]
        (expect synced)
        (expect= next-tree {})
        (expect (not (exists? (.. d "/root"))))))
    (cleanup d))

  (let [d (temp-dir)
        path "ssh/authorizedKeys"]
    (let [(tree ok) (write-changes d {} { "root" { "1" "key" } })]
      (expect ok)
      (let [(next-tree synced)
            (sync-output d tree { "ssh" { "authorizedKeys" {} } } path)]
        (expect synced)
        (expect= next-tree {})
        (expect (not (exists? (.. d "/root"))))))
    (cleanup d))

  (let [d (temp-dir)
        path "ssh/authorizedKeys"]
    (let [(tree ok) (write-changes d {} { "root" { "1" "old" } })]
      (expect ok)
      (let [(next-tree synced)
            (sync-output d tree { "ssh" { "authorizedKeys" { "root" { "1" "new" } } } } path)]
        (expect synced)
        (expect= next-tree { "root" { "1" "new" } })
        (expect= (read-file (.. d "/root")) "new\n"))
      (let [(same-tree synced)
            (sync-output d { "root" { "1" "new" } } "not-a-table" path)]
        (expect (not synced))
        (expect= same-tree { "root" { "1" "new" } })
        (expect= (read-file (.. d "/root")) "new\n"))
      (let [(same-tree synced)
            (sync-output d { "root" { "1" "new" } } { "ssh" "bad" } path)]
        (expect (not synced))
        (expect= same-tree { "root" { "1" "new" } })
        (expect= (read-file (.. d "/root")) "new\n")))
    (cleanup d))

  (let [d (temp-dir)
        path "ssh/authorizedKeys"]
    (let [(tree ok) (write-changes d {} { "root" { "1" "old" } })]
      (expect ok)
      (let [t1 (write-changes d tree { "root" 42 })]
        (expect (table= t1 tree))
        (expect= (read-file (.. d "/root")) "old\n")
        (let [t2 (write-changes d t1 { "root" { "1" "" } })]
          (expect (table= t2 tree))
          (expect= (read-file (.. d "/root")) "old\n")
          (let [t3 (write-changes d t2 { "root" { "1" "old" }
                                         "bad user" { "1" "x" } })]
            (expect (table= t3 tree))
            (expect= (fs.file-type (.. d "/bad user")) nil)
            (let [t4 (write-changes d t3 { "root" {} })]
              (expect= t4 {})
              (expect (not (exists? (.. d "/root")))))))))
    (cleanup d))

  (let [d (temp-dir)]
    (write-user d "alice" { "1" "key" })
    (expect (exists? (.. d "/alice")))
    (expect= (read-file (.. d "/alice")) "key\n")
    (expect= (% (ll.lstat (append-path d "alice") 3) 512) 384)
    (expect= (string.sub (string.match (temp-path d "alice") "/([^/]+)$") 1 1) ".")
    (expect= (fs.file-type (temp-path d "alice")) nil)
    (ll.mkdir (append-path d "bob"))
    (expect (not (write-user d "bob" { "1" "key" })))
    (expect= (fs.file-type (append-path d "bob")) :directory)
    (expect= (fs.file-type (temp-path d "bob")) nil)
    (cleanup d))

  (let [d (temp-dir)
        path "ssh/authorizedKeys"
        old { "root" { "1" "old" } }]
    (let [(tree ok) (write-changes d {} old)]
      (expect ok)
      (expect= tree old))
    (ll.mkdir (append-path d "bob"))
    (let [(next-tree synced)
          (sync-output d old { "ssh" { "authorizedKeys" { "bob" { "1" "key" } } } } path)]
      (expect (not synced))
      (expect (table= next-tree old))
      (expect= (read-file (.. d "/root")) "old\n")
      (expect= (fs.file-type (append-path d "bob")) :directory)
      (expect= (fs.file-type (temp-path d "bob")) nil))
    (cleanup d))

  (let [d (temp-dir)
        path "ssh/authorizedKeys"
        old { "root" { "1" "old" } "bob" { "1" "bob" } }]
    (let [(tree ok) (write-changes d {} old)]
      (expect ok)
      (expect= tree old))
    (os.remove (append-path d "bob"))
    (ll.mkdir (append-path d "bob"))
    (write-file (append-path (append-path d "bob") "x") "x")
    (let [(next-tree synced)
          (sync-output d old { "ssh" { "authorizedKeys" { "root" { "1" "old" } } } } path)]
      (expect (not synced))
      (expect (table= next-tree old))
      (expect= (fs.file-type (append-path d "bob")) :directory))
    (cleanup d))

  (let [d (temp-dir)]
    (write-file (.. d "/dan") "f1\n")
    (write-file (.. d "/geoffrey") "rr\n")
    (write-file (.. d "/.keep") "hidden\n")
    (let [baseline (read-baseline d)]
      (expect= baseline.dan { "1" "f1" })
      (expect= baseline.geoffrey { "1" "rr" })
      (expect= (. baseline ".keep") nil)
      (write-changes d baseline { "dan" { "1" "f1" } })
      (expect (exists? (.. d "/dan")))
      (expect (not (exists? (.. d "/geoffrey"))))
      (expect (exists? (.. d "/.keep"))))
    (cleanup d))

  (var calls 0)
  (let [note (make-ready-notifier true (fn [] (set calls (+ calls 1)) true))]
    (note)
    (note)
    (note)
    (expect= calls 1))
  (set calls 0)
  (let [note (make-ready-notifier true (fn [] (set calls (+ calls 1)) false))]
    (note)
    (note)
    (expect= calls 2))
  (set calls 0)
  (let [note (make-ready-notifier false (fn [] (set calls (+ calls 1)) true))]
    (note)
    (expect= calls 0))
  (let [d (temp-dir)
        p (.. d "/ready")]
    (expect (write-ready-to p))
    (expect= (read-file p) "ready\n")
    (expect (not (write-ready-to (.. p "/nope"))))
    (cleanup d)))

(fn run []
  (let [{ : out-path : notify : watched-service : path } (parse-args arg)
        service (assert (svc.open watched-service))
        ready (make-ready-notifier notify write-ready)]
    (var tree (read-baseline out-path))
    (each [_ _ (service:events)]
      (let [(next-tree synced)
            (sync-output out-path tree (service:output ".") path)]
        (set tree next-tree)
        (if synced
            (ready)
            (do
              (io.stderr:write "watch-ssh-keys: sync failed, exiting\n")
              (os.exit 1)))))))

{ : run }
