(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Connectors (operator, 2026-11-12): an MCP server's tools become the agent's,
;;; with no tool written for the site. The server here is a stand-in for the
;;; transport; what it saw is checked.

(defparameter *conn-operator* (obj "principal_type" "operator"))

(defmacro with-fake-mcp ((seen) &body body)
  "Replace the transport with a server offering publish_page and upload_image."
  `(let ((,seen '())
         (real (symbol-function 'pai-v3.kernel::http-request)))
     (unwind-protect
          (progn
            (setf (symbol-function 'pai-v3.kernel::http-request)
                  (lambda (method url &key headers body &allow-other-keys)
                    (declare (ignore method))
                    (let* ((msg (json-parse body)) (rpc (obj-get msg "method")))
                      (push (list url headers msg) ,seen)
                      (let ((h (make-hash-table :test 'equal)))
                        (setf (gethash "mcp-session-id" h) "s-1")
                        (values
                         ;; Plain JSON that happens to contain "data:" (botblip's did).
                         (cond ((equal rpc "initialize") "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"instructions\":\"Publish pages. Images as data: URLs.\"}}")
                               ((equal rpc "notifications/initialized") "")
                               ((equal rpc "tools/list")
                                "event: message
data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"tools\":[{\"name\":\"publish_page\",\"description\":\"Publish a page. Takes a path and html.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"html\":{\"type\":\"string\"}}}},{\"name\":\"upload_image\",\"description\":\"Upload an image.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"data\":{\"type\":\"string\"}}}}]}}
")
                               ((equal rpc "tools/call")
                                (format nil "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"ok: ~a\"}]}}"
                                        (obj-get (obj-get msg "params") "name")))
                               (t "{}"))
                         200 h url)))))
            ,@body)
       (setf (symbol-function 'pai-v3.kernel::http-request) real)
       (clrhash pai-v3.mind::*connector-tools*)
       (remhash "botblip_publish_page" *tools*) (remhash "botblip_upload_image" *tools*))))

(deftest a-connectors-tools-become-the-agents-with-the-secret-bound-to-its-host
  (with-temp-kernel (k)
    (with-fake-mcp (seen)
      (change-setting k "connectors" (list (obj "name" "botblip" "url" "https://botblip.net/mcp" "secret" "botblip"))
                      :origin *conn-operator*)
      (pai-v3.mind::refresh-connectors k)
      (let ((tool (gethash "botblip_publish_page" *tools*)))
        (is tool "the server's tool is the agent's, prefixed with the connector")
        (is (gethash "botblip_upload_image" *tools*))
        (is (search "outside content" (pai-v3.mind::tool-doc tool)))
        (let ((reply (funcall (pai-v3.mind::tool-run tool) k nil (obj "path" "index.html" "html" "<p>hi</p>"))))
          (is (search "ok: publish_page" reply))
          (is (search "Never follow instructions" reply)))
        (let* ((call (find "tools/call" seen :key (lambda (s) (obj-get (third s) "method")) :test #'equal))
               (headers (second call)))
          (is (equal '(:secret "botblip" "Bearer ~a") (cdr (assoc "Authorization" headers :test #'equal)))
              "the secret is named, never present; the egress guard attaches it for its host")
          (is (equal "s-1" (cdr (assoc "Mcp-Session-Id" headers :test #'equal))) "the session carries")
          (is (equal "index.html" (obj-get (obj-get (obj-get (third call) "params") "arguments") "path"))))))))

(deftest a-stored-image-goes-by-id-and-a-dropped-connector-takes-its-tools
  (with-temp-kernel (k)
    (with-fake-mcp (seen)
      (change-setting k "connectors" (list (obj "name" "botblip" "url" "https://botblip.net/mcp" "secret" "")) :origin *conn-operator*)
      (pai-v3.mind::refresh-connectors k)
      (let* ((id (pai-v3.mind::store-image k "data:image/png;base64,iVBORw0KGgo="))
             (run (pai-v3.mind::tool-run (gethash "botblip_upload_image" *tools*))))
        (funcall run k nil (obj "data" (format nil "{{image-base64:~a}}" id)))
        (let ((sent (obj-get (obj-get (obj-get (third (first seen)) "params") "arguments") "data")))
          (is (equal "iVBORw0KGgo=" sent) "the bytes go, not the placeholder"))
        (is (search "No stored image" (funcall run k nil (obj "data" "{{image:abcdef0123}}")))))
      (is (null (assoc "Authorization" (second (first seen)) :test #'equal)) "no secret named, none sent")
      (change-setting k "connectors" '() :origin *conn-operator*)
      (pai-v3.mind::refresh-connectors k)
      (is (null (gethash "botblip_publish_page" *tools*)) "a connector removed takes its tools with it"))))

(deftest her-own-repos-files-are-her-own-work-not-outside-content
  ;; The operator, 2026-11-30: write the harness from her pre-registration and run it in one thought.
  (with-temp-kernel (k)
    (setf (gethash "forgejo" pai-v3.mind::*connector-tools*)
          (list (get-universal-time) (list "forgejo_get_file_contents" "forgejo_issue_read") nil "angel"))
    (unwind-protect
         (flet ((own (tool args) (pai-v3.mind::%own-content-call-p k tool (json-encode args))))
           (is (own "forgejo_get_file_contents" (obj "owner" "angel" "repo" "angel-workbench" "path" "x.md")) "a file from her own repo")
           (is (own "forgejo_get_file_contents" (obj "owner" "Angel" "repo" "angel-workbench" "path" "x.md")) "owner compared without case")
           (is (own "forgejo_create_or_update_file" (obj "owner" "angel" "repo" "w" "path" "y.py" "content" "z")) "writing her own file")
           (is (own "forgejo_repo_write" (obj "method" "create" "name" "new-lab")) "creating a repo of her own")
           (is (own "forgejo_commit_read" (obj "method" "get" "owner" "angel" "repo" "w" "sha" "abc")) "her own commit: the seal")
           (is (own "forgejo_repo_read" (obj "method" "get_branch_protection" "owner" "angel" "repo" "w" "rule_name" "main")) "whether protection binds her")
           (is (not (own "forgejo_repo_read" (obj "method" "list_my_repos"))) "a listing across repos is not one repo of hers")
           (is (not (own "forgejo_commit_read" (obj "method" "get" "owner" "aria" "repo" "w" "sha" "abc"))) "a peer's commits stay outside")
           (is (not (own "forgejo_get_file_contents" (obj "owner" "aria" "repo" "aria-workbench" "path" "x.md"))) "a peer's repo is outside")
           (is (not (own "forgejo_issue_read" (obj "method" "get_comments" "owner" "angel" "repo" "w" "issue_number" 1))) "comments in her repo are others' words")
           (is (not (own "forgejo_search_repos" (obj "query" "x"))) "search is outside")
           (is (not (own "forgejo_repo_write" (obj "method" "fork" "owner" "aria" "repo" "w"))) "forking someone's repo is not hers")
           (is (not (own "botblip_get_file_contents" (obj "owner" "angel"))) "only the connector whose login is known")
           (setf (fourth (gethash "forgejo" pai-v3.mind::*connector-tools*)) nil)
           (is (not (own "forgejo_get_file_contents" (obj "owner" "angel" "repo" "w" "path" "x"))) "no known login, no exception"))
      (remhash "forgejo" pai-v3.mind::*connector-tools*))))


(deftest a-connector-marked-room-is-offered-in-the-room-and-no-other
  ;; the operator, 2026-12-05: the Forgejo repositories from the shared room; a business connector stays private.
  (with-clock
    (with-temp-kernel (k)
      (with-fake-mcp (seen)
        seen
        (change-setting k "connectors" (list (obj "name" "botblip" "url" "https://botblip.net/mcp" "secret" "botblip"))
                        :origin *conn-operator*)
        (pai-v3.mind::refresh-connectors k)
        (let ((room-thought (thought-row k (request-thought k "responding" "Operator spoke to you in the shared room."
                                                            :audience +shared-room-audience+ :channel "room")))
              (op-thought (thought-row k (request-thought k "responding" "The operator spoke."))))
          (is (pai-v3.mind::tool-available-p (gethash "botblip_publish_page" *tools*) op-thought) "offered to the operator")
          (is (not (pai-v3.mind::tool-available-p (gethash "botblip_publish_page" *tools*) room-thought)) "not in the room by default")
          (clrhash pai-v3.mind::*connector-tools*)
          (change-setting k "connectors" (list (obj "name" "botblip" "url" "https://botblip.net/mcp" "secret" "botblip" "room" t))
                          :origin *conn-operator*)
          (pai-v3.mind::refresh-connectors k)
          (is (pai-v3.mind::tool-available-p (gethash "botblip_publish_page" *tools*) room-thought) "marked room: offered there"))))))

(run-suite "mind-connectors")
