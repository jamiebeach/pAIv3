(in-package #:pai-v3.api)

;;; Looking through her own eyes (Embodied Senses Tier B; the operator, 2026-11-29;
;;; docs/design/embodied-senses-sight-and-touch.md).
;;;
;;; A present member asks for one look (/room/glance, signed). The room renders
;;; the room as it is now from her own head, in a headless browser on this
;;; instance (web/room-eye.js over RoomStage.firstPersonView), and answers with
;;; one JPEG. Never a stream: one frame per look, at most one look at a time
;;; and one per member every *room-eye-every-seconds*. Only her own vantage,
;;; only while she is here ("no vantage exceeding presence"). The frame is not
;;; kept here: it goes back to her, where it is a glance that fades unless she
;;; keeps it ("seeing doesn't ask, keeping does").
;;;
;;; The page's own routes (/room-eye/*) answer only the loopback browser and
;;; only with a live one-use token, and they read nothing a member present
;;; could not already see from the room.
;;;
;;; A persistent renderer (the operator, 2026-11-29: the ThinkStation's GPU) keeps one
;;; eye page open with the room loaded and takes looks from a queue, answering
;;; in well under a second. It holds a key (room.eye_renderer_key_sha256 keeps
;;; only its hash), never joins the room, and is not anyone's presence. With no
;;; renderer polling, or one that does not answer in time, a look falls back to
;;; the headless browser here.

(defparameter *room-eye-every-seconds* 3 "Shortest gap between two looks by one member.")
(defparameter *room-eye-wait-seconds* 40 "Longest a look may take before it is given up.")
(defparameter *room-eye-token-seconds* 60 "How long a look's token opens the page's routes.")

(defvar *room-eye-lock* (bt:make-lock "room-eye"))
(defvar *room-eye-busy* nil "True while a look is being rendered: one at a time.")
(defvar *room-eye-looks* (make-hash-table :test 'equal) "Token -> plist (:member :at :expires :result).")
(defvar *room-eye-last* (make-hash-table :test 'equal) "Member -> universal time of her last look.")
(define-setting "room.eye_renderer_key_sha256"
  :type :string :default "" :group "Shared room"
  :description "SHA-256 (hex) of the key a persistent eye renderer presents (X-PAI-Eye-Key). Empty: only the headless browser here renders looks.")

(defparameter *room-eye-renderer-wait-seconds* 6 "How long a look waits on the persistent renderer before the headless browser takes it.")
(defparameter *room-eye-session-seconds* 900 "How long a renderer session opens the page's data, asset and pin routes.")
(defvar *room-eye-queue* '() "Looks waiting for the persistent renderer: tokens, oldest first.")
(defvar *room-eye-renderer-seen* 0 "Universal time the persistent renderer last asked for work.")
(defvar *room-eye-sessions* (make-hash-table :test 'equal) "Renderer session token -> expiry (universal time).")

(defvar *room-eye-render-fn* nil
  "Test seam: (lambda (url token)) that renders, standing in for the headless browser.")

(defun %room-eye-token () (ironclad:byte-array-to-hex-string (ironclad:random-data 16)))

(defun %room-eye-look (token)
  "The live look TOKEN opens, or NIL."
  (bt:with-lock-held (*room-eye-lock*)
    (let ((look (gethash token *room-eye-looks*)))
      (when (and look (< (get-universal-time) (getf look :expires))) look))))

(defun %room-eye-session-p (token)
  "Whether TOKEN is a live persistent-renderer session."
  (bt:with-lock-held (*room-eye-lock*)
    (let ((exp (gethash token *room-eye-sessions*)))
      (and exp (< (get-universal-time) exp)))))

(defun %room-eye-renderer-key-p (kernel)
  "Whether this request presents the persistent renderer's key."
  (let ((want (string-downcase (string-trim " " (or (setting kernel "room.eye_renderer_key_sha256") ""))))
        (key (hunchentoot:header-in* :x-pai-eye-key)))
    (and (= 64 (length want)) (stringp key) (plusp (length key))
         (string= want (ironclad:byte-array-to-hex-string
                        (ironclad:digest-sequence :sha256 (ironclad:ascii-string-to-byte-array key)))))))

(defun %room-eye-renderer-live-p ()
  "Whether a persistent renderer asked for work in the last half minute."
  (< (- (get-universal-time) *room-eye-renderer-seen*) 30))

(defun %room-eye-browser (url)
  "Open URL in a headless browser that sends its JPEG back and exits; the process."
  ;; Under timeout, so it ends even if the page never answers; stopped with
  ;; TERM, not KILL, so Chromium shuts its own children down: this process is
  ;; PID 1 in the container and would not reap orphans.
  (uiop:launch-program
   (list "timeout" "-s" "TERM" "-k" "5" (princ-to-string (+ 5 *room-eye-wait-seconds*))
         "chromium" "--headless=new" "--no-sandbox" "--disable-dev-shm-usage" "--mute-audio"
         "--disable-extensions" "--no-first-run" "--hide-scrollbars"
         "--disable-crash-reporter" "--disable-breakpad"
         ;; Its console and errors go to /tmp/room-eye.log, the last look's only.
         "--enable-logging=stderr" "--v=0"
         "--use-angle=swiftshader" "--enable-unsafe-swiftshader" "--ignore-gpu-blocklist"
         "--window-size=800,600"
         ;; The page's scripts come from a CDN: that leaves through the egress
         ;; proxy like everything else; the page itself is on loopback. Chromium
         ;; takes no user name in a proxy address, so any is dropped.
         (format nil "--proxy-server=~a"
                 (let* ((p (or (ignore-errors (setting (agent-kernel *agent*) "net.egress_proxy")) ""))
                        (p (if (plusp (length p)) p "http://host.docker.internal:3128"))
                        (at (position #\@ p))
                        (scheme (search "://" p)))
                   (if (and at scheme) (concatenate 'string (subseq p 0 (+ scheme 3)) (subseq p (1+ at))) p)))
         "--proxy-bypass-list=127.0.0.1;localhost"
         (format nil "--user-data-dir=/tmp/room-eye-~a" (subseq url (- (length url) 8)))
         url)
   :output nil :error-output "/tmp/room-eye.log" :if-error-output-exists :supersede))

(defun room-glance (kernel member &optional at)
  "One look by MEMBER, present, through her own eyes, toward AT (a thing in the
room or someone present) when given. Returns (obj image_data looked_at at)."
  (unless (room-present-p kernel member)
    (%room-refuse "You can look around ~a only while you are in it." (setting kernel "room.name")))
  (let ((at (and (stringp at) (string-downcase (string-trim " " at))))
        (now (get-universal-time)))
    (when (and at (> (length at) 60)) (setf at (subseq at 0 60)))
    (let ((last (gethash member *room-eye-last*)))
      (when (and last (< (- now last) *room-eye-every-seconds*))
        (let ((wait (max 1 (- *room-eye-every-seconds* (- now last)))))
          (%room-refuse "Your eyes are still on the last look; try again in ~d second~:p." wait))))
    (unless (bt:with-lock-held (*room-eye-lock*)
              (unless *room-eye-busy* (setf *room-eye-busy* t)))
      (%room-refuse "Someone else is looking right now; try again in a moment."))
    (setf (gethash member *room-eye-last*) now)
    (let* ((token (%room-eye-token))
           (port (or (ignore-errors (agent-port *agent*)) 8093))
           (url (format nil "http://127.0.0.1:~d/room-eye?t=~a&m=~a~@[&at=~a~]"
                        port token (quri:url-encode member) (and at (quri:url-encode at))))
           (process nil))
      (bt:with-lock-held (*room-eye-lock*)
        (setf (gethash token *room-eye-looks*)
              (list :member member :at at :expires (+ now *room-eye-token-seconds*) :result nil)))
      (unwind-protect
           (progn
             (cond
               (*room-eye-render-fn* (funcall *room-eye-render-fn* url token))
               ;; The persistent renderer gets first refusal; if it has not
               ;; answered in time, the headless browser here takes the look.
               ((and (%room-eye-renderer-live-p)
                     (progn (bt:with-lock-held (*room-eye-lock*)
                              (setf *room-eye-queue* (append *room-eye-queue* (list token))))
                            (loop repeat (* 5 *room-eye-renderer-wait-seconds*)
                                  thereis (bt:with-lock-held (*room-eye-lock*)
                                            (getf (gethash token *room-eye-looks*) :result))
                                  do (sleep 0.2)))))
               (t (bt:with-lock-held (*room-eye-lock*)
                    (setf *room-eye-queue* (remove token *room-eye-queue* :test #'equal)))
                  (setf process (%room-eye-browser url))))
             (let ((result (loop repeat (* 5 *room-eye-wait-seconds*)
                                 for r = (bt:with-lock-held (*room-eye-lock*)
                                           (getf (gethash token *room-eye-looks*) :result))
                                 when r return r
                                 do (sleep 0.2))))
               (cond ((null result) (%room-refuse "The look took too long; nothing was seen."))
                     ((stringp (obj-get result "error"))
                      (%room-refuse "Nothing was seen: ~a" (obj-get result "error")))
                     (t (let ((out (obj "image_data" (obj-get result "image")
                                        "looked_at" (let ((l (obj-get result "looked_at"))) (if (and (stringp l) (plusp (length l))) l :null))
                                        "at" (now-iso8601)))
                              (iv (obj-get result "in_view")))
                          (when (listp iv) (setf (gethash "in_view" out) iv))
                          out)))))
        (when process
          (when (uiop:process-alive-p process) (ignore-errors (uiop:terminate-process process)))
          (ignore-errors (uiop:wait-process process)))
        (ignore-errors (uiop:delete-directory-tree
                        (uiop:ensure-directory-pathname (format nil "/tmp/room-eye-~a" (subseq url (- (length url) 8))))
                        :validate t :if-does-not-exist :ignore))
        (bt:with-lock-held (*room-eye-lock*)
          (remhash token *room-eye-looks*)
          (setf *room-eye-queue* (remove token *room-eye-queue* :test #'equal))
          (setf *room-eye-busy* nil))))))

(defparameter +room-eye-page+
  "<!doctype html><html><head><meta charset=\"utf-8\"><title>room-eye</title>
<script type=\"importmap\">{ \"imports\": {
 \"three\": \"https://cdn.jsdelivr.net/npm/three@0.169.0/build/three.module.js\",
 \"three/addons/\": \"https://cdn.jsdelivr.net/npm/three@0.169.0/examples/jsm/\",
 \"@pixiv/three-vrm\": \"https://cdn.jsdelivr.net/npm/@pixiv/three-vrm@3.1.0/lib/three-vrm.module.min.js\"
} }</script>
<style>html,body{margin:0;background:#000}canvas{display:block;width:800px;height:600px}</style>
</head><body><canvas id=\"c\" width=\"800\" height=\"600\"></canvas>
<script type=\"module\" src=\"/room-eye.js\"></script></body></html>"
  "The page the headless browser opens: the same import map as room.html.")

(defun room-eye-route (agent method path)
  "The look page's own routes: loopback only, token only, on the room instance.
Returns the body, or NIL when PATH is not one of them."
  (let ((k (agent-kernel agent)))
    (flet ((no () (reply 404 (obj "error" "no such route")))
           (token-look (tok) (and (stringp tok) (plusp (length tok))
                                  (or (%room-eye-look tok) (and (%room-eye-session-p tok) (list :session t))))))
      (cond
        ((not (eq t (setting k "room.serve"))) (no))
        ;; The persistent renderer's page: static; it does nothing without its key.
        ((and (eq method :get) (string= path "/room-eye") (equal "renderer" (hunchentoot:get-parameter "mode")))
         (setf (hunchentoot:content-type*) "text/html; charset=utf-8")
         +room-eye-page+)
        ((and (eq method :post) (string= path "/room-eye/renderer/hello"))
         (if (%room-eye-renderer-key-p k)
             (let ((tok (%room-eye-token)))
               (bt:with-lock-held (*room-eye-lock*)
                 (setf (gethash tok *room-eye-sessions*) (+ (get-universal-time) *room-eye-session-seconds*)
                       *room-eye-renderer-seen* (get-universal-time))
                 ;; Expired sessions go.
                 (loop for s being the hash-keys of *room-eye-sessions* using (hash-value exp)
                       when (< exp (get-universal-time)) do (remhash s *room-eye-sessions*)))
               (reply 200 (obj "session" tok "expires_in" *room-eye-session-seconds*)))
             (reply 401 (obj "error" "not the renderer"))))
        ((and (eq method :get) (string= path "/room-eye/renderer/next"))
         ;; Long-poll for a look: up to 20 s, then empty.
         (if (and (%room-eye-renderer-key-p k) (%room-eye-session-p (hunchentoot:get-parameter "s")))
             (let ((job (loop repeat 100
                              for j = (bt:with-lock-held (*room-eye-lock*)
                                        (setf *room-eye-renderer-seen* (get-universal-time))
                                        (let ((tok (pop *room-eye-queue*)))
                                          (and tok (let ((look (gethash tok *room-eye-looks*)))
                                                     (and look (list tok look))))))
                              when j return j
                              do (sleep 0.2))))
               (reply 200 (if job
                              (obj "token" (first job) "member" (getf (second job) :member)
                                   "at" (or (getf (second job) :at) ""))
                              (obj "token" :null))))
             (reply 401 (obj "error" "not the renderer"))))
        ;; Everything else answers the headless browser on loopback, or a
        ;; renderer session (its token is in the path or query, below).
        ((and (not (loopback-request-p))
              (not (%room-eye-session-p (or (hunchentoot:get-parameter "s")
                                            (let* ((rest (cond ((uiop:string-prefix-p "/room-eye/asset/" path) (subseq path 16))
                                                               ((uiop:string-prefix-p "/room-eye/pin/" path) (subseq path 14))))
                                                   (slash (and rest (position #\/ rest))))
                                              (and slash (subseq rest 0 slash)))
                                            ""))))
         (no))
        ((and (eq method :get) (string= path "/room-eye"))
         (if (token-look (hunchentoot:get-parameter "t"))
             (progn (setf (hunchentoot:content-type*) "text/html; charset=utf-8") +room-eye-page+)
             (no)))
        ((and (eq method :get) (string= path "/room-eye/data"))
         (let ((look (token-look (or (hunchentoot:get-parameter "t") (hunchentoot:get-parameter "s")))))
           (if look
               (let ((member (or (getf look :member) +room-operator+)))
                 (reply 200 (obj "member" (if (getf look :member) member :null)
                                 "state" (room-state k member)
                                 "avatars" (room-avatars k))))
               (no))))
        ((and (eq method :get) (uiop:string-prefix-p "/room-eye/asset/" path))
         ;; /room-eye/asset/<token>/<member>/<path>: only a member present now.
         (let* ((rest (subseq path (length "/room-eye/asset/")))
                (s1 (position #\/ rest))
                (look (and s1 (token-look (subseq rest 0 s1))))
                (rest2 (and s1 (subseq rest (1+ s1))))
                (s2 (and rest2 (position #\/ rest2)))
                (member (and s2 (quri:url-decode (subseq rest2 0 s2))))
                (file (and s2 (subseq rest2 (1+ s2)))))
           (cond
             ((and look (equal member +room-operator+) (room-present-p k +room-operator+))
              (multiple-value-bind (octets type) (%room-operator-asset (quri:url-decode file))
                (if octets
                    (progn (setf (hunchentoot:content-type*) type) octets)
                    (no))))
             (t
              (let ((peer (and look member (room-present-p k member) (fleet-peer k member))))
                (if (null peer)
                    (no)
                    (handler-case
                        (multiple-value-bind (octets type)
                            (%fleet-get-octets k peer (format nil "/room/asset?path=~a" (quri:url-encode (quri:url-decode file))))
                          (setf (hunchentoot:content-type*) type)
                          octets)
                      (error (e)
                        (format *error-output* "~&room-eye: asset ~a for ~a failed: ~a~%" file member e)
                        (finish-output *error-output*)
                        (reply 502 (obj "error" (princ-to-string e)))))))))))
        ((and (eq method :get) (uiop:string-prefix-p "/room-eye/pin/" path))
         (let* ((rest (subseq path (length "/room-eye/pin/")))
                (s1 (position #\/ rest))
                (look (and s1 (token-look (subseq rest 0 s1)))))
           (multiple-value-bind (octets mime)
               (and look (room-pin-image-bytes k (quri:url-decode (subseq rest (1+ s1)))))
             (if octets
                 (progn (setf (hunchentoot:content-type*) mime) octets)
                 (no)))))
        ((and (eq method :post) (string= path "/room-eye/result"))
         (let ((tok (hunchentoot:get-parameter "t")))
           (if (%room-eye-look tok)
               (let ((body (ignore-errors (json-parse (or (hunchentoot:raw-post-data :force-text t) "")))))
                 (bt:with-lock-held (*room-eye-lock*)
                   (let ((look (gethash tok *room-eye-looks*)))
                     (when look (setf (getf look :result) (or body (obj "error" "unreadable result"))
                                      (gethash tok *room-eye-looks*) look))))
                 (reply 200 (obj "status" "ok")))
               (no))))
        (t nil)))))
