(import-macros { : define-tests : expect : expect= } :anoia.assert)

(fn path-type [pathname]
  (let [{ : file-type } (require :anoia.fs)]
    (file-type pathname)))

(fn file-exists? [pathname]
  (= (path-type pathname) :file))

(fn state-valid? [pathname]
  (if (not (file-exists? pathname))
      false
      (let [(ok content)
            (pcall
             (fn []
               (let [f (assert (io.open pathname :r))
                     s (f:read "*a")]
                 (f:close)
                 s)))]
        (and ok (= content "ok")))))

(fn stale-lock? [lock]
  (file-exists? lock))

(fn handle-not-modified [stale url]
  (if stale
      (error "unexpected HTTP 304 while publishing with a stale lock")
      (print (.. url " not modified, already up to date"))))

(fn validate-string-key! [k top]
  (when (= k "")
    (error "empty key"))
  (when (> (# k) 255)
    (error (.. "key too long (length " (# k) ")")))
  (when (or (string.find k "/" 1 true) (string.find k "\0" 1 true))
    (error (.. "invalid key " (string.format "%q" k))))
  (when (or (= k ".") (= k "..") (= (string.sub k 1 1) "."))
    (error (.. "invalid key " (string.format "%q" k))))
  (when (= (string.sub k -4) ".new")
    (error (.. "reserved key suffix " (string.format "%q" k))))
  (when (and top (or (= k "state") (= k ".lock")))
    (error (.. "reserved key " (string.format "%q" k)))))

(fn validate-number-key! [k]
  (when (not (and (= (math.type k) :integer) (> k 0)))
    (error (.. "invalid numeric key " (tostring k)))))

(fn add-parents [paths path]
  (let [parts []]
    (each [part (string.gmatch path "([^/]+)")]
      (table.insert parts part))
    (for [i 1 (- (# parts) 1)]
      (let [anc (table.concat parts "/" 1 i)]
        (when (not= (. paths anc) :file)
          (tset paths anc :directory))))))

(fn validate-desired-paths [paths]
  (each [path _ (pairs paths)]
    (let [parts []]
      (each [part (string.gmatch path "([^/]+)")]
        (table.insert parts part))
      (for [i 1 (- (# parts) 1)]
        (let [anc (table.concat parts "/" 1 i)]
          (when (= (. paths anc) :file)
            (error (.. "path conflict: " anc " is a file, parent of " path))))))))

;; rxi-json decodes null as nil, so null object values and array slots
;; are treated as absent.
(fn analyze-tree [tree]
  (when (not= (type tree) :table)
    (error "top-level JSON value must be an object"))
  (let [paths {}]
    (fn walk [node prefix top]
      (var saw-string false)
      (var saw-number false)
      (let [out {}]
        (each [k v (pairs node)]
          (let [kt (type k)]
            (when (not (or (= kt :string) (= kt :number)))
              (error (.. "unsupported key type " kt)))
            (if (= kt :string)
                (do (validate-string-key! k top)
                    (set saw-string true))
                (do (validate-number-key! k)
                    (set saw-number true)))
            (when (and saw-string saw-number)
              (error "mixed string and number keys in one object"))
            (let [name (tostring k)]
              (when (> (# name) 255)
                (error (.. "path component too long (length " (# name) ")")))
              (let [path (if (= prefix "") name (.. prefix "/" name))
                    vt (type v)]
                (when (>= (# path) 4096)
                  (error (.. "path too long (length " (# path) ")")))
                (if (= vt :string)
                    (do
                      (when (= v "")
                        (error (.. "empty string leaf at " path)))
                      (tset out name v)
                      (tset paths path :file)
                      (add-parents paths path))
                    (= vt :table)
                    (tset out name (walk v path false))
                    (error (.. "non-string leaf at " path " (" vt ")")))))))
        out))
    (let [norm (walk tree "" true)]
      (validate-desired-paths paths)
      (values norm paths))))

(fn cleanup-action [desired path kind]
  (let [want (. desired path)]
    (if (or (= want nil) (not= want kind))
        :remove
        (if (= kind :directory) :recurse :keep))))

(fn read-dir [pathname]
  (let [{ : opendir : readdir : closedir } (require :lualinux)]
    (let [(dh errno) (opendir pathname)]
      (when (not dh)
        (error (.. "cannot open " pathname ": errno " (tostring errno))))
      (let [names []]
        (var running true)
        (while running
          (let [(name err) (readdir dh)]
            (if name
                (when (not (or (= name ".") (= name "..")))
                  (table.insert names name))
                (if (= err 0)
                    (set running false)
                    (do
                      (closedir dh)
                      (error (.. "cannot read " pathname ": errno " (tostring err))))))))
        (let [(ok errno) (closedir dh)]
          (when (not ok)
            (error (.. "cannot close " pathname ": errno " (tostring errno)))))
        names))))

(fn remove-path! [pathname]
  (let [ty (path-type pathname)]
    (when ty
      (if (= ty :directory)
          (do
            (each [_ name (ipairs (read-dir pathname))]
              (remove-path! (.. pathname "/" name)))
            (let [{ : rmdir } (require :lualinux)]
              (let [(ok errno) (rmdir pathname)]
                (when (not ok)
                  (error (.. "cannot rmdir " pathname ": errno " (tostring errno)))))))
          (let [(ok err) (os.remove pathname)]
            (when (not ok)
              (error (.. "cannot remove " pathname ": " (tostring err)))))))))

(fn cleanup-dir [outputs rel desired]
  (let [dirpath (if (= rel "") outputs (.. outputs "/" rel))]
    (each [_ name (ipairs (read-dir dirpath))]
      (when (not (and (= rel "") (= name ".lock")))
        (let [child-rel (if (= rel "") name (.. rel "/" name))
              child-path (.. outputs "/" child-rel)
              ty (path-type child-path)]
          (when ty
            (case (cleanup-action desired child-rel ty)
              :remove (remove-path! child-path)
              :recurse (cleanup-dir outputs child-rel desired)
              :keep nil)))))))

(fn commit [dest norm paths last-modified]
  (let [outputs (.. dest "/.outputs")
        lock (.. outputs "/.lock")
        state (.. outputs "/state")]
    (let [lock-type (path-type lock)]
      (when (and lock-type (not= lock-type :file))
        (error (.. "lock path is not a regular file: " lock))))
    (let [(f ferr) (io.open lock :w)]
      (when (not f)
        (error (.. "cannot create " lock ": " (tostring ferr))))
      (let [(ok err) (: f :close)]
        (when (not ok)
          (error (.. "cannot close " lock ": " (tostring err))))))
    (when (path-type state)
      (remove-path! state))
    (cleanup-dir outputs "" paths)
    (let [{ : open } (require :anoia.svc)
          service (open dest)]
      (service:output "." norm)
      (service:output "state" "ok")
      (service:close))
    (when (not (state-valid? state))
      (error (.. "state output invalid at " state)))
    (let [{ : utime } (require :lualinux)]
      (let [(ok errno) (utime state last-modified)]
        (when (not ok)
          (error (.. "cannot utime " state ": errno " (tostring errno))))))
    (let [(ok err) (os.remove lock)]
      (when (not ok)
        (error (.. "cannot remove " lock ": " (tostring err)))))))

(fn http-get [http url stale state]
  (let [{ : setenv : lstat } (require :lualinux)]
    (setenv "HTTP_ACCEPT" "application/json")
    (if stale
        (http.fetch url)
        (let [mtime (if (state-valid? state) (lstat state 12) nil)
              previously (or mtime 0)]
          (http.fetch url "i" previously)))))

(fn download-with [url dest http]
  (let [outputs (.. dest "/.outputs")
        lock (.. outputs "/.lock")
        state (.. outputs "/state")
        stale (stale-lock? lock)]
    (match (http-get http url stale state)
      (nil 10 _)
      (handle-not-modified stale url)

      (nil code str)
      (error (.. "error " code ": " str))

      (body { : last-modified })
      (let [json (require :json)
            decoded (json.decode body)
            (norm paths) (analyze-tree decoded)]
        (commit dest norm paths last-modified)))))

(fn download [url dest]
  (download-with url dest (require :fetch)))

(define-tests
  (fn temp-dir []
    (let [p (assert (io.popen "mktemp -d" :r))
          d (string.gsub (: p :read "l") "%s+$" "")]
      (: p :close)
      d))
  (fn read-file [p]
    (let [f (assert (io.open p :r))
          s (f:read "*a")]
      (f:close)
      s))
  (fn write-file [p s]
    (let [f (assert (io.open p :w))]
      (f:write s)
      (f:close)))
  (fn mk-outputs [d]
    (os.execute (.. "mkdir -p " d "/.outputs")))
  (fn publish-tree [d tree]
    (let [(norm paths) (analyze-tree tree)]
      (commit d norm paths 12345)))
  (fn rejects [tree]
    (expect (not (pcall analyze-tree tree))))
  (fn deep-tree [n seg]
    (var node "x")
    (for [_ 1 n]
      (set node { seg node }))
    node)

  (let [(norm paths) (analyze-tree {})]
    (expect= norm {})
    (expect= paths {}))

  (rejects nil)
  (rejects "x")
  (rejects 1)
  (rejects true)
  (rejects { "state" "x" })
  (rejects { ".lock" "x" })
  (rejects { "a/../state" "x" })
  (rejects { "./state" "x" })
  (rejects { "state/x" "x" })
  (rejects { "a/.." "x" })
  (rejects { "a/b" "x" })
  (rejects { "" "x" })
  (rejects { ".hidden" "x" })
  (rejects { "." "x" })
  (rejects { ".." "x" })
  (rejects { "a\0b" "x" })
  (let [(_ paths) (analyze-tree { "a" { "state" "x" } })]
    (expect= (. paths "a/state") :file))
  (rejects { "a" "x" 1 "y" })
  (rejects { 0 "x" })
  (rejects { -1 "x" })
  (rejects { 1.5 "x" })
  (let [(norm paths) (analyze-tree { 1 "x" 2 "y" })]
    (expect= (. norm "1") "x")
    (expect= (. paths "1") :file)
    (expect= (. paths "2") :file))
  (rejects { "a" 1 })
  (rejects { "a" true })
  (rejects { "a" { "b" false } })
  (rejects { "a" "x" "a/b" "y" })
  (rejects { "a" "" })
  (rejects { "a" { "b" "" } })
  (rejects { "a.new" "x" })
  (rejects { "a" { "b.new" "x" } })
  (rejects { "a.new" { "b" "x" } })
  (let [k255 (string.rep "a" 255)]
    (expect (pcall analyze-tree { k255 "x" })))
  (rejects { (string.rep "a" 256) "x" })
  (let [seg (string.rep "a" 255)]
    (expect (pcall analyze-tree (deep-tree 16 seg)))
    (rejects (deep-tree 17 seg)))
  (expect (not (pcall validate-desired-paths { "a" :file "a/b" :file })))
  (let [(_ paths) (analyze-tree { "a" { "b" "x" "c" { "d" "y" } } "e" {} "f" [] })]
    (expect= paths { "a" :directory
                    "a/b" :file
                    "a/c" :directory
                    "a/c/d" :file }))

  (expect= (cleanup-action { "a" :file "d" :directory } "a" :file) :keep)
  (expect= (cleanup-action { "a" :file "d" :directory } "a" :directory) :remove)
  (expect= (cleanup-action { "d" :directory } "d" :directory) :recurse)
  (expect= (cleanup-action { "a" :file } "a" :directory) :remove)
  (expect= (cleanup-action {} "x" :file) :remove)

  (let [d (temp-dir)
        lock (.. d "/.lock")
        dir (.. d "/dir")
        fifo (.. d "/fifo")]
    (expect (not (stale-lock? lock)))
    (write-file lock "")
    (expect (stale-lock? lock))
    (write-file lock "ok")
    (expect (file-exists? lock))
    (expect (state-valid? lock))
    (write-file lock "bad")
    (expect (not (state-valid? lock)))
    (os.execute (.. "mkdir " dir " && mkfifo " fifo))
    (expect (not (file-exists? dir)))
    (expect (not (file-exists? fifo)))
    (expect (not (state-valid? dir)))
    (expect (not (state-valid? fifo)))
    (expect (not (state-valid? (.. d "/missing"))))
    (expect (not (stale-lock? dir)))
    (expect (not (stale-lock? fifo)))
    (os.execute (.. "rm -rf " d)))

  (expect (not (pcall handle-not-modified true "http://example")))
  (expect (pcall handle-not-modified false "http://example"))

  (let [d (temp-dir)
        outputs (.. d "/.outputs")
        lock (.. outputs "/.lock")
        state (.. outputs "/state")
        seen []]
    (mk-outputs d)
    (write-file (.. outputs "/a") "x")
    (write-file lock "")
    (let [http { :fetch (fn [a b c]
                          (table.insert seen { :a a :b b :c c })
                          (values nil 10 "not modified")) }]
      (expect (not (pcall download-with "http://example" d http))))
    (expect= (os.getenv "HTTP_ACCEPT") "application/json")
    (expect= (# seen) 1)
    (expect= (. (. seen 1) :a) "http://example")
    (expect= (. (. seen 1) :b) nil)
    (expect= (path-type lock) :file)
    (expect= (read-file (.. outputs "/a")) "x")
    (expect (not (state-valid? state)))
    (os.execute (.. "rm -rf " d)))

  (let [d (temp-dir)
        outputs (.. d "/.outputs")
        lock (.. outputs "/.lock")
        state (.. outputs "/state")
        seen []]
    (mk-outputs d)
    (write-file (.. outputs "/a") "x")
    (write-file state "ok")
    (let [http { :fetch (fn [a b c]
                          (table.insert seen { :a a :b b :c c })
                          (values nil 10 "not modified")) }]
      (download-with "http://example" d http))
    (expect= (os.getenv "HTTP_ACCEPT") "application/json")
    (expect= (. (. seen 1) :b) "i")
    (expect= (type (. (. seen 1) :c)) :number)
    (expect= (path-type lock) nil)
    (expect= (read-file (.. outputs "/a")) "x")
    (expect (state-valid? state))
    (os.execute (.. "rm -rf " d)))

  (let [d (temp-dir)]
    (mk-outputs d)
    (publish-tree d { "a" "x" "dir" { "b" "y" } })
    (expect= (read-file (.. d "/.outputs/a")) "x")
    (expect= (read-file (.. d "/.outputs/dir/b")) "y")
    (expect= (path-type (.. d "/.outputs/.lock")) nil)
    (expect= (path-type (.. d "/.outputs/state")) :file)
    (let [ll (require :lualinux)
          ino1 (ll.lstat (.. d "/.outputs/a") 2)
          _ (publish-tree d { "a" "x" "dir" { "b" "y" } })
          ino2 (ll.lstat (.. d "/.outputs/a") 2)]
      (expect= ino1 ino2))
    (publish-tree d { "a" { "b" "y" } })
    (expect= (path-type (.. d "/.outputs/a")) :directory)
    (expect= (read-file (.. d "/.outputs/a/b")) "y")
    (expect= (path-type (.. d "/.outputs/dir/b")) nil)
    (publish-tree d { "a" "x" })
    (expect= (path-type (.. d "/.outputs/a")) :file)
    (expect= (read-file (.. d "/.outputs/a")) "x")
    (publish-tree d { "e" {} "f" [] })
    (expect= (path-type (.. d "/.outputs/e")) nil)
    (expect= (path-type (.. d "/.outputs/f")) nil)
    (expect= (path-type (.. d "/.outputs/a")) nil)
    (expect= (path-type (.. d "/.outputs/dir")) nil)
    (os.execute (.. "rm -rf " d)))

  (let [d (temp-dir)]
    (mk-outputs d)
    (publish-tree d { "a" "x" })
    (let [bad (string.rep "a" 300)]
      (expect (not (pcall publish-tree d { bad "x" }))))
    (expect= (read-file (.. d "/.outputs/a")) "x")
    (expect= (path-type (.. d "/.outputs/.lock")) nil)
    (expect (state-valid? (.. d "/.outputs/state")))
    (os.execute (.. "rm -rf " d)))

  (let [d (temp-dir)]
    (mk-outputs d)
    (os.execute (.. "mkfifo " d "/.outputs/.lock"))
    (expect (not (pcall publish-tree d { "a" "x" })))
    (expect= (path-type (.. d "/.outputs/.lock")) :fifo)
    (os.execute (.. "rm -rf " d)))

  (let [d (temp-dir)
        seg (string.rep "d" 255)]
    (mk-outputs d)
    (publish-tree d { "a" "x" })
    (expect (not (pcall publish-tree d (deep-tree 16 seg))))
    (expect= (path-type (.. d "/.outputs/.lock")) :file)
    (expect (not (state-valid? (.. d "/.outputs/state"))))
    (publish-tree d { "a" "x" })
    (expect= (path-type (.. d "/.outputs/.lock")) nil)
    (expect (state-valid? (.. d "/.outputs/state")))
    (expect= (read-file (.. d "/.outputs/state")) "ok")
    (os.execute (.. "rm -rf " d))))

(fn run []
  (match (pcall download (. arg 1) (. arg 2))
    (true _) nil
    (false err)
    (do
      (io.stderr:write (.. "json-to-fstree: " (tostring err) "\n"))
      (os.exit 1))))

{ : run }
