(in-package #:pai-v3.api)

;;; The Commons Room Radio (Slice 3; hourly public world headlines summarized
;;; in a consistent broadcaster voice on the local model).
;;;
;;; - Feeds and explicit host allowlist live strictly in private config/settings
;;;   (blank by default -> disabled with zero outbound traffic).
;;; - Bulletins are strictly public headlines only (zero operator/agent PII).
;;; - Ephemeral RAM cache only (zero ledger events); async background refresh
;;;   with short timeouts so a sleeping local model or offline feed means no
;;;   bulletin rather than a stuck room.
;;; - Passive in room-state: NEVER auto-wakes agents on the hour. Agents see a
;;;   one-line headline in :where-i-am and pull the full broadcast only on
;;;   demand via interact(object="radio", action="listen") as untrusted content.

(define-setting "room.radio_feeds"
  :type :string :default "" :group "Shared room"
  :description "Optional newline- or comma-separated public RSS/Atom feed URLs for the hourly room radio (blank disables; falls back to PAI_ROOM_RADIO_FEEDS).")
(define-setting "room.radio_allowed_hosts"
  :type :string :default "" :group "Shared room"
  :description "Explicit comma-separated allowlist of hostnames the room radio may fetch (falls back to PAI_ROOM_RADIO_ALLOWED_HOSTS). Only URLs on this allowlist are ever requested.")
(define-setting "room.radio_refresh_minutes"
  :type :integer :min 15 :max 360 :default 60 :group "Shared room"
  :description "How often the room radio refreshes its hourly broadcast (in minutes).")
(define-setting "room.radio_host_name"
  :type :string :default "Milo" :group "Shared room"
  :description "Broadcaster name for the shared room radio.")

(define-setting "room.radio_sponsor_share"
  :type :integer :min 0 :max 100 :default 25 :group "Shared room"
  :description "Percent of bulletins that carry one of the operator's sponsor segments (0 turns them off).")
(define-setting "room.radio_sponsors_file"
  :type :string :default "" :group "Shared room"
  :description "Where the operator's sponsor segments are kept (blank: radio-sponsors.txt in this instance's home). Each segment is the sponsor's name on its first line and the read below it; segments are separated by a line of ---.")

;;; Sponsor segments (the operator, 2026-11-29): the operator's own short reads, mixed
;;; into the rotation and labeled as sponsored, so the agents know a person with
;;; a message wrote them, not the news. Read verbatim, never through the model.

(defparameter *radio-sponsor-most-chars* 600 "Longest sponsor read kept.")
(defvar *room-radio-last-sponsor* nil "The read last aired, so the same one never plays twice running.")
(defvar *room-radio-sponsors-fn* nil "Test seam: (lambda (kernel) -> list of (sponsor . text)).")
(defvar *room-radio-roll-fn* nil "Test seam: (lambda () -> 0..99), the roll for whether a bulletin is sponsored.")

(defun %radio-trim (s) (string-trim '(#\Space #\Tab #\Return #\Newline) s))

(defun %parse-radio-sponsors (text)
  "Sponsor segments from TEXT: blocks split on lines of ---, each the sponsor's
name on its first non-blank line and the read below it. A block with no read is skipped."
  (let ((blocks '()) (current '()))
    (flet ((flush ()
             (let* ((lines (remove-if (lambda (l) (zerop (length (%radio-trim l)))) (reverse current)))
                    (name (and lines (%radio-trim (first lines))))
                    (read (and (rest lines) (format nil "~{~a~^ ~}" (mapcar #'%radio-trim (rest lines))))))
               (when (and name (plusp (length name)) read (plusp (length read)))
                 (push (cons (subseq name 0 (min 80 (length name)))
                             (subseq read 0 (min *radio-sponsor-most-chars* (length read))))
                       blocks)))
             (setf current '())))
      (with-input-from-string (in (or text ""))
        (loop for line = (read-line in nil)
              while line
              do (if (string= "---" (%radio-trim line))
                     (flush)
                     (push line current))))
      (flush))
    (nreverse blocks)))

(defun %radio-sponsors (kernel)
  "The operator's sponsor segments, read fresh each time so edits need no restart; NIL when none."
  (if *room-radio-sponsors-fn*
      (funcall *room-radio-sponsors-fn* kernel)
      (let* ((set (%radio-trim (or (setting kernel "room.radio_sponsors_file") "")))
             (env (or (uiop:getenv "PAI_ROOM_RADIO_SPONSORS_FILE") ""))
             (path (cond ((plusp (length set)) set)
                         ((plusp (length env)) env)
                         (t (merge-pathnames "radio-sponsors.txt" (user-homedir-pathname))))))
        (ignore-errors
          (when (probe-file path)
            (%parse-radio-sponsors (uiop:read-file-string path :external-format :utf-8)))))))

(defun %choose-radio-sponsor (sponsors share roll last)
  "One of SPONSORS when ROLL (0..99) falls under SHARE percent, never LAST when
another is there; NIL otherwise."
  (when (and sponsors (< roll share))
    (let ((pool (or (remove last sponsors :test #'equal) sponsors)))
      (nth (random (length pool)) pool))))

(defvar *room-radio-lock* (bt:make-lock "room-radio"))
(defvar *room-radio-cache* nil "Plist (:key :fetched-at :failed-at :summary :full).")
(defvar *room-radio-fetching* nil)
(defvar *room-radio-fetch-fn* nil "Test seam: (lambda (url) -> xml-string-or-nil).")
(defvar *room-radio-host-fn* nil "Test seam: (lambda (kernel stories) -> (values headline bulletin)).")

(defun %split-config-list (raw)
  (when (and (stringp raw) (plusp (length raw)))
    (loop for part in (uiop:split-string raw :separator '(#\, #\Newline #\Return))
          for clean = (string-trim '(#\Space #\Tab) part)
          when (plusp (length clean)) collect clean)))

(defun %radio-url-host (url)
  (when (and (stringp url) (uiop:string-prefix-p "https://" (string-downcase url)))
    (let* ((rest (subseq url 8))
           (slash (or (position #\/ rest) (length rest)))
           (hostport (subseq rest 0 slash))
           (colon (position #\: hostport)))
      (string-downcase (if colon (subseq hostport 0 colon) hostport)))))

(defun %radio-allowed-hosts (kernel)
  (let ((raw (or (let ((v (setting kernel "room.radio_allowed_hosts")))
                   (and (stringp v) (plusp (length (string-trim " " v))) v))
                 (uiop:getenv "PAI_ROOM_RADIO_ALLOWED_HOSTS"))))
    (mapcar #'string-downcase (%split-config-list raw))))

(defun %radio-feed-urls (kernel)
  (let* ((raw (or (let ((v (setting kernel "room.radio_feeds")))
                    (and (stringp v) (plusp (length (string-trim " " v))) v))
                  (uiop:getenv "PAI_ROOM_RADIO_FEEDS")))
         (allowed (%radio-allowed-hosts kernel)))
    (when allowed
      (loop for u in (%split-config-list raw)
            for host = (%radio-url-host u)
            when (and host (member host allowed :test #'string=))
              collect (cons host u)))))

(defun %decode-xml-entities (s)
  (let ((out (or s "")))
    (dolist (pair '(("&amp;" . "&") ("&lt;" . "<") ("&gt;" . ">")
                    ("&quot;" . "\"") ("&#39;" . "'") ("&#x27;" . "'")
                    ("&apos;" . "'") ("&nbsp;" . " ") ("&#8217;" . "'")
                    ("&#8216;" . "'") ("&#8220;" . "\"") ("&#8221;" . "\"")
                    ("&#8211;" . "-") ("&#8212;" . "—")))
      (let ((from (car pair)) (to (cdr pair)))
        (loop for pos = (search from out) while pos
              do (setf out (concatenate 'string (subseq out 0 pos) to (subseq out (+ pos (length from))))))))
    out))

(defun %strip-html-and-cdata (s)
  (let* ((text (or s ""))
         (text (let ((p (search "<![CDATA[" text)))
                 (if p
                     (let* ((after (subseq text (+ p 9)))
                            (end (search "]]>" after)))
                       (if end (subseq after 0 end) after))
                     text)))
         (text (%decode-xml-entities text))
         (plain (with-output-to-string (o)
                  (let ((in-tag nil))
                    (loop for ch across text do
                      (cond ((char= ch #\<) (setf in-tag t))
                            ((char= ch #\>) (setf in-tag nil) (write-char #\Space o))
                            ((not in-tag) (write-char ch o)))))))
         (norm (with-output-to-string (o)
                 (let ((sp t))
                   (loop for ch across plain do
                     (if (member ch '(#\Space #\Tab #\Newline #\Return))
                         (unless sp (write-char #\Space o) (setf sp t))
                         (progn (write-char ch o) (setf sp nil))))))))
    (string-trim '(#\Space) norm)))

(defun %xml-tag-text (chunk tag)
  (let* ((low (string-downcase chunk))
         (open (concatenate 'string "<" tag))
         (start (search open low)))
    (when start
      (let ((gt (position #\> chunk :start (+ start (length open)))))
        (when gt
          (let* ((close (concatenate 'string "</" tag ">"))
                 (end (search close low :start2 (1+ gt))))
            (when end
              (%strip-html-and-cdata (subseq chunk (1+ gt) end)))))))))

(defun %parse-feed-stories (xml source-host &key (limit 4))
  "Extract up to LIMIT public (title, summary) story objects from RSS or Atom XML."
  (when (and (stringp xml) (plusp (length xml)))
    (let* ((low (string-downcase xml))
           (marker (cond ((search "<item" low) "<item")
                         ((search "<entry" low) "<entry")
                         (t nil)))
           (end-marker (if (equal marker "<item") "</item>" "</entry>"))
           (stories '()))
      (when marker
        (loop with pos = 0
              while (< (length stories) limit)
              for s = (search marker low :start2 pos)
              while s
              for e = (search end-marker low :start2 s)
              while e
              do (let* ((chunk (subseq xml s (+ e (length end-marker))))
                        (title (%xml-tag-text chunk "title"))
                        (desc (or (%xml-tag-text chunk "description")
                                  (%xml-tag-text chunk "summary")
                                  "")))
                   (when (and (stringp title) (> (length title) 4))
                     (push (obj "source" source-host
                                "title" (subseq title 0 (min 140 (length title)))
                                "summary" (subseq desc 0 (min 240 (length desc))))
                           stories)))
                 (setf pos (+ e (length end-marker)))))
      (nreverse stories))))

(defun %fetch-feed-xml (url allowed-hosts)
  "Fetch RSS/Atom URL strictly within ALLOWED-HOSTS (at most 2 same-allowlist redirects)."
  (ignore-errors
    (loop with current = url
          repeat 3
          for host = (%radio-url-host current)
          unless (and host (member host allowed-hosts :test #'string=))
            do (return nil)
          do (multiple-value-bind (body status headers)
                 (http-request :get current
                               :headers '(("User-Agent" . "pai-commons-radio/1.0")
                                          ("Accept" . "application/rss+xml, application/atom+xml, application/xml, text/xml"))
                               :connect-timeout 4 :read-timeout 6 :max-redirects 0)
               (cond
                 ((and (integerp status) (<= 200 status 299) (stringp body))
                  (return body))
                 ((and (integerp status) (member status '(301 302 303 307 308))
                       (hash-table-p headers) (stringp (gethash "location" headers)))
                  (setf current (gethash "location" headers)))
                 (t (return nil)))))))

(defun %strip-think-blocks (text)
  "Strip optional <think>...</think> reasoning wrapper emitted by local Qwen models."
  (let ((out (or text "")))
    (loop for start = (search "<think>" out :test #'char-equal)
          while start
          for end = (search "</think>" out :start2 (+ start 7) :test #'char-equal)
          do (setf out (if end
                           (concatenate 'string (subseq out 0 start) (subseq out (+ end 8)))
                           (subseq out 0 start))))
    (string-trim '(#\Space #\Tab #\Newline #\Return) out)))

(defun %radio-host-profile (kernel)
  "Return the explicit 'radio' route profile only (never silently falling back to paid default)."
  (let* ((routes (setting kernel "llm.routes"))
         (entries (and (hash-table-p routes) (obj-get routes "radio"))))
    (when (and (listp entries) entries)
      (ignore-errors (pai-v3.mind:profile-for kernel "radio")))))

(defun %summarize-radio-bulletin (kernel stories)
  "Summarize 1-2 public stories in the room radio host's voice on the local model.
Strict PII boundary: prompt contains ONLY public headlines/blurbs. Returns
(values headline bulletin) or (values nil nil) quietly when model is unavailable."
  (when stories
    (if *room-radio-host-fn*
        (funcall *room-radio-host-fn* kernel stories)
        (let ((profile (%radio-host-profile kernel)))
          (when profile
            (ignore-errors
              (let* ((host (let ((n (setting kernel "room.radio_host_name")))
                             (if (and (stringp n) (plusp (length n))) n "Milo")))
                     (sys (format nil "You are ~a, the voice of a quiet independent commons radio station. Given 1 or 2 public headlines and blurbs, deliver one brief, warm, grounded hourly radio update in 2 to 3 short spoken sentences (under 420 characters). Stay strictly faithful to the provided items — never invent facts, never address any listener by name, no hype or clickbait, no markdown or bullet lists. Output plain spoken prose only." host))
                     (user (with-output-to-string (o)
                             (format o "Public headlines for this hour's brief:~%")
                             (dolist (st stories)
                               (format o "- [~a] ~a~@[ — ~a~]~%"
                                       (obj-get st "source") (obj-get st "title")
                                       (let ((s (obj-get st "summary"))) (and (plusp (length s)) s))))))
                     (reply (pai-v3.mind:complete kernel profile
                                                  (list (obj "role" "system" "content" sys)
                                                        (obj "role" "user" "content" user))
                                                  :lane "radio"))
                     (clean (%strip-think-blocks (obj-get reply "content" ""))))
                (when (plusp (length clean))
                  (let* ((bulletin (subseq clean 0 (min 500 (length clean))))
                         (headline (obj-get (first stories) "title")))
                    (values headline bulletin))))))))))

(defun %refresh-radio-now (kernel feeds allowed-hosts)
  "Rotate across configured FEEDS, pull up to 2 public stories, and voice a bulletin."
  (let* ((n (length feeds))
         (rot (if (plusp n) (mod (floor (now) 3600) n) 0))
         (ordered (append (subseq feeds rot) (subseq feeds 0 rot)))
         (picked '()))
    (dolist (pair ordered)
      (when (< (length picked) 2)
        (let* ((host (car pair))
               (url (cdr pair))
               (xml (if *room-radio-fetch-fn*
                        (ignore-errors (funcall *room-radio-fetch-fn* url))
                        (%fetch-feed-xml url allowed-hosts)))
               (items (%parse-feed-stories xml host :limit 2)))
          (when items (push (first items) picked)))))
    (setf picked (nreverse picked))
    (when picked
      (multiple-value-bind (headline bulletin) (%summarize-radio-bulletin kernel picked)
        (when (and (stringp headline) (plusp (length headline))
                   (stringp bulletin) (plusp (length bulletin)))
          (let* ((host (let ((h (setting kernel "room.radio_host_name")))
                         (if (and (stringp h) (plusp (length h))) h "Milo")))
                 (at (now-iso8601))
                 (sponsor (%choose-radio-sponsor (%radio-sponsors kernel)
                                                 (or (setting kernel "room.radio_sponsor_share") 0)
                                                 (if *room-radio-roll-fn* (funcall *room-radio-roll-fn*) (random 100))
                                                 *room-radio-last-sponsor*))
                 (bulletin (if sponsor
                               (format nil "~a~%~%This hour is brought to you by ~a~:[.~;~] ~a" bulletin (car sponsor)
                                       (let ((n (car sponsor))) (and (plusp (length n)) (find (char n (1- (length n))) ".!?"))) (cdr sponsor))
                               bulletin))
                 (summary (obj "host" host "headline" headline "at" at))
                 (full (obj "host" host "headline" headline "bulletin" bulletin
                            "stories" (mapcar (lambda (s) (obj "source" (obj-get s "source") "title" (obj-get s "title"))) picked)
                            "at" at)))
            (when sponsor
              (setf *room-radio-last-sponsor* sponsor
                    (gethash "sponsor" summary) (car sponsor)
                    (gethash "sponsor" full) (car sponsor)))
            (values summary full)))))))

(defun %room-radio-cached (kernel &key sync)
  "Return (values summary-obj full-obj) from RAM cache; refreshes asynchronously when stale."
  (let* ((feeds (%radio-feed-urls kernel))
         (allowed (%radio-allowed-hosts kernel)))
    (when feeds
      (let* ((key (format nil "~{~a~^,~}" (mapcar #'cdr feeds)))
             (ttl (* 60 (max 15 (or (setting kernel "room.radio_refresh_minutes") 60))))
             (now-s (now))
             (stale nil)
             (sum nil)
             (full nil))
        (bt:with-lock-held (*room-radio-lock*)
          (let ((same (equal key (getf *room-radio-cache* :key)))
                (fetched (getf *room-radio-cache* :fetched-at))
                (failed (getf *room-radio-cache* :failed-at)))
            (when same
              (setf sum (getf *room-radio-cache* :summary)
                    full (getf *room-radio-cache* :full)))
            (unless (or (and same fetched (< (- now-s fetched) ttl))
                        (and same failed (< (- now-s failed) 600))
                        *room-radio-fetching*)
              (setf stale t *room-radio-fetching* t))))
        (when stale
          (flet ((do-refresh ()
                   (unwind-protect
                        (multiple-value-bind (new-sum new-full)
                            (ignore-errors (%refresh-radio-now kernel feeds allowed))
                          (bt:with-lock-held (*room-radio-lock*)
                            (if (and (hash-table-p new-sum) (hash-table-p new-full))
                                (setf *room-radio-cache* (list :key key :fetched-at (now) :failed-at nil
                                                               :summary new-sum :full new-full)
                                      sum new-sum full new-full)
                                (setf *room-radio-cache*
                                      (list :key key
                                            :fetched-at (and (equal key (getf *room-radio-cache* :key))
                                                             (getf *room-radio-cache* :fetched-at))
                                            :failed-at (now)
                                            :summary (and (equal key (getf *room-radio-cache* :key))
                                                          (getf *room-radio-cache* :summary))
                                            :full (and (equal key (getf *room-radio-cache* :key))
                                                       (getf *room-radio-cache* :full)))))))
                     (bt:with-lock-held (*room-radio-lock*)
                       (setf *room-radio-fetching* nil)))))
            (if (or sync *room-radio-fetch-fn* *room-radio-host-fn*)
                (do-refresh)
                (bt:make-thread #'do-refresh :name "room-radio-refresh"))))
        (values sum full)))))

(defun room-radio-summary (kernel)
  "Compact radio metadata for room-state (host, headline, at) or NIL when quiet."
  (nth-value 0 (%room-radio-cached kernel)))

(defun room-radio-full (kernel)
  "Full current radio broadcast (host, headline, bulletin, stories, at) or NIL."
  (nth-value 1 (%room-radio-cached kernel)))
