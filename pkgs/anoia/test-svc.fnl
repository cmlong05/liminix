(local svc (require :svc))
(local { : view } (require :fennel))

(local ex (svc.open "./example-output"))

(assert (= (ex:output "name") "eth1"))

(assert (=
         (table.concat (ex:output "colours"))
         (table.concat { :red "ff0000" :green "00ff00" :blu "0000ff" :black "000000" })))

(assert (=
         (table.concat (ex:output "addresses"))
         (table.concat {:1 {:attribute "a11"}
                        :3 {:attribute "a33"}
                        :5 {:attribute "a55"}
                        :6 {:attribute "a66"}})))

(let [dir (. arg 1)
      ex2 (svc.open dir)]
  (ex2:output "fish" "food")
  (ex2:output "nested/path/name" "value")
  (ex2:output "nested/path/complex" {
                                     :attribute "val"
                                     :other "42"
                                     })
  ;; write-value must compare the whole file, not its first line: a value
  ;; that starts with the same line as the old multi-line content still has
  ;; to replace it (json-to-fstree publishes decoded strings, e.g. keys).
  (ex2:output "multiline" "first\nsecond")
  (assert (= (ex2:output "multiline") "first\nsecond"))
  (ex2:output "multiline" "first")
  (let [f (assert (io.open (.. dir "/.outputs/multiline") :r))
        contents (f:read "*a")]
    (f:close)
    (assert (= contents "first")))
  ;; an empty output is absent, and reads as nil rather than ""
  (ex2:output "empty-read" "")
  (assert (= (ex2:output "empty-read") nil)))
