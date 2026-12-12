(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

(deftest file-access-is-off-until-configured
  (with-temp-kernel (k)
    (is (obj-get (host-folder-request k (obj "action" "folders")) "error"))))

(deftest file-tool-cannot-use-the-administration-token
  (with-temp-kernel (k)
    (change-setting k "host_files.url" "http://host.docker.internal:8770"
                    :origin (obj "principal_type" "operator"))
    (let ((calls nil))
      (let ((*host-files-post* (lambda (url headers body)
                                (push (list url headers (json-parse body)) calls)
                                (values (json-encode (obj "text" "synthetic code")) 200))))
        (let ((tool (gethash "host_files" *tools*)))
          (is (member tool (tools-for (list :audience "operator"))))
          (is (not (member tool (tools-for (list :audience "peers" :communicating t)))))
          (is (search "synthetic code"
                      (funcall (pai-v3.mind::tool-run tool) k 1
                               (obj "action" "read" "folder" "demo" "path" ".git/HEAD" "admin" t))))
          (is (equal "http://host.docker.internal:8770/run" (first (first calls))))
          (is (equal '(:secret "host-files" "Bearer ~a")
                     (cdr (assoc "Authorization" (second (first calls)) :test #'equal))))
          (is (null (obj-get (third (first calls)) "admin")))
          (funcall (pai-v3.mind::tool-run tool) k 1 (obj "action" "write"))
          (is (= 1 (length calls))))
        (host-folder-request k (json-parse "{\"folders\":[]}") :admin t)
        (is (equal "http://host.docker.internal:8770/folders" (first (first calls))))
        (is (equal '(:secret "host-files-admin" "Bearer ~a")
                   (cdr (assoc "Authorization" (second (first calls)) :test #'equal))))))))

(deftest the-own-workspace-is-a-folder-that-needs-no-bridge-or-shell
  ;; Bead v3-590: a brief that read mail first had no shell, and host_files
  ;; refused /agent/workspace, so her own notes were out of reach.
  (with-temp-kernel (k)
    (let* ((root (uiop:ensure-directory-pathname (format nil "/tmp/own-ws-~d/" (random 1000000))))
           (outside (uiop:ensure-directory-pathname (format nil "/tmp/own-ws-out-~d/" (random 1000000))))
           (tool (gethash "host_files" *tools*))
           (calls 0))
      (ensure-directories-exist (merge-pathnames "notes/" root))
      (ensure-directories-exist outside)
      (with-open-file (o (merge-pathnames "fitness_regimen.md" root) :direction :output :if-exists :supersede)
        (write-string "OFF-SEASON: bench 3x5" o))
      (with-open-file (o (merge-pathnames "secret.txt" outside) :direction :output :if-exists :supersede)
        (write-string "not hers" o))
      (sb-posix:symlink (namestring (merge-pathnames "secret.txt" outside)) (namestring (merge-pathnames "link.txt" root)))
      (change-setting k "shell.workspace" (namestring root) :origin (obj "principal_type" "operator"))
      (let ((*host-files-post* (lambda (url headers body) (declare (ignore url headers body)) (incf calls)
                                 (values (json-encode (obj "folders" (list (obj "id" "demo" "path" "Z:/dev/demo")))) 200))))
        (flet ((run (&rest args) (json-parse (funcall (pai-v3.mind::tool-run tool) k 1 (apply #'obj args)))))
          (is (search "OFF-SEASON" (obj-get (run "action" "read" "folder" "workspace" "path" "fitness_regimen.md") "text"))
              "read by folder id")
          (is (search "OFF-SEASON" (obj-get (run "action" "read" "path" (format nil "~afitness_regimen.md" (namestring root))) "text"))
              "read by its absolute path, as she tried")
          (let ((alias (format nil "/tmp/own-ws-alias-~d" (random 1000000))))
            ;; Angel's container mounts the workspace at /agent/workspace and
            ;; /home/pai/workspace: another name for the same directory counts.
            (sb-posix:symlink (string-right-trim "/" (namestring root)) alias)
            (is (search "OFF-SEASON" (obj-get (run "action" "read" "path" (format nil "~a/fitness_regimen.md" alias)) "text"))
                "read by the other name for the workspace")
            (is (obj-get (run "action" "read" "path" (format nil "~a/../own-ws-out/secret.txt" alias)) "error")
                "and still no climbing out from it"))
          (is (= 0 calls) "none goes through the bridge")
          (let ((names (mapcar (lambda (e) (obj-get e "name")) (obj-get (run "action" "list" "folder" "workspace") "entries"))))
            (is (member "fitness_regimen.md" names :test #'equal))
            (is (member "notes" names :test #'equal)))
          (is (obj-get (run "action" "read" "folder" "workspace" "path" "../own-ws-out/secret.txt") "error") "no climbing out")
          (is (obj-get (run "action" "read" "folder" "workspace" "path" "link.txt") "error") "a link out is refused")
          (change-setting k "host_files.url" "http://host.docker.internal:8770" :origin (obj "principal_type" "operator"))
          (let ((ids (mapcar (lambda (f) (obj-get f "id")) (obj-get (run "action" "folders") "folders"))))
            (is (equal '("workspace" "demo") ids) "listed beside the shared folders")))))))

(run-suite "mind-host-files")
