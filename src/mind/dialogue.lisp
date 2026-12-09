(in-package #:pai-v3.mind)

;;; Dialogue (agent doc §10; spec §5.2). Conversation is channel-neutral: one
;;; relationship across many surfaces. Each turn is stored with its rendered
;;; text and token estimate at write time, and with its audience, so context
;;; assembly is a bounded indexed read filtered by who may see it (spec §16.5).

(define-event-type "turn.received"
  :schema (("channel" :string)         ; web, app, telegram, voice, ...
           ("audience" :string)        ; "operator" or "person:<id>" or "peer:<id>"
           ("speaker" :string)         ; display name of the verified principal
           ("text" :string)
           ("origin" :object)          ; verified origin attestation (spec §16.5)
           ("images" :array :optional)          ; ids of images kept in the blob store
           ("camera_images" :array :optional)   ; the operator's camera with this turn: seen, not shown in the chat
           ("semantic_affect" :boolean :optional))
  ;; A pasted document or a long answer is kept whole (bead v3-ggn).
  :max-bytes 131072)

(define-event-type "reply.delivered"
  :schema (("channel" :string)
           ("audience" :string)
           ("text" :string)
           ("in_reply_to" :integer :optional)
           ("interrupted" :boolean :optional)    ; partial reply kept (EXT-3)
           ("interim" :boolean :optional)       ; said between steps; the turn goes on
           ("canned" :boolean :optional)        ; answered without a thought (fastpath.lisp)
           ("time_echo_stripped" :boolean :optional)) ; a copied turn-time tail was cut (v3-3ki)
  :max-bytes 131072)

(define-event-type "dialogue.overheard"
  ;; Turns the microphone heard that were not said to me: a meeting the
  ;; operator sat in while the avatar listened hands-free, two hours of it
  ;; recorded as their words (operator, 2026-11-09). The turns stay in the
  ;; ledger; this says what they were, and everything that reads them says so.
  :schema (("audience" :string) ("event_ids" :array) ("from" :string) ("to" :string) ("note" :string)))

(define-event-type "notice.posted"
  :schema (("channel" :string)
           ("audience" :string)
           ("text" :string)
           ("importance" :string)
           ("time_echo_stripped" :boolean :optional)))

(defun %clock-label (iso)
  "2026-10-12T08:05:00Z -> 2026-10-12 08:05"
  (format nil "~a ~a" (subseq iso 0 10) (subseq iso 11 16)))

(defun %render (event speaker text)
  (format nil "[~a ~a] ~a: ~a"
          (%clock-label (event-at event))
          (obj-get (event-payload event) "channel")
          speaker text))

(defparameter +overheard-speaker+ "Overheard (not said to me)")

(defun %reduce-overheard (db event)
  (dolist (id (obj-get (event-payload event) "event_ids"))
    (let ((row (sql-row db "SELECT speaker,rendered FROM working_dialogue WHERE event_id=?1 AND kind='turn' LIMIT 1" id)))
      (sql-exec db "INSERT OR IGNORE INTO overheard_turns(event_id,at) VALUES(?1,?2)" id (event-at event))
      (when (and row (not (equal (first row) +overheard-speaker+)))
        (let* ((rendered (second row)) (mark (search (format nil "] ~a: " (first row)) rendered))
               (new (if mark
                        (format nil "~a] ~a: ~a" (subseq rendered 0 mark) +overheard-speaker+
                                (subseq rendered (+ mark (length (first row)) 4)))
                        rendered)))
          (sql-exec db "UPDATE working_dialogue SET speaker=?2,rendered=?3,tokens=?4 WHERE event_id=?1"
                    id +overheard-speaker+ new (estimate-tokens new)))))))

(defun overheard-p (kernel event-id)
  "True when turn EVENT-ID was marked as overheard, not said to me."
  (and (sql-value (kernel-db kernel) "SELECT 1 FROM overheard_turns WHERE event_id=?1 LIMIT 1" event-id) t))

(defun %reduce-dialogue (db event)
  (when (string= (event-type event) "dialogue.overheard")
    (return-from %reduce-dialogue (%reduce-overheard db event)))
  (let* ((p (event-payload event))
         (type (event-type event))
         (speaker (cond ((string= type "turn.received") (obj-get p "speaker"))
                        ((string= type "notice.posted") "Notice")
                        (t "Me")))
         (text (cond ((eq t (obj-get p "interrupted"))
                      (concatenate 'string (obj-get p "text") " [interrupted]"))
                     ((obj-get p "images")
                      (format nil "~a [~d image~:p attached]" (obj-get p "text") (length (obj-get p "images"))))
                     (t (obj-get p "text"))))
         (rendered (%render event speaker text)))
    (sql-exec db "INSERT INTO working_dialogue(event_id,audience,channel,speaker,kind,rendered,tokens,at,reply_to) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)"
              (event-id event) (obj-get p "audience") (obj-get p "channel") speaker
              (subseq type 0 (position #\. type)) rendered (estimate-tokens rendered)
              (event-at event) (obj-get p "in_reply_to"))))

(define-projection "working_dialogue"
  :kind :inline
  :version 3
  :consumes ("turn.received" "reply.delivered" "notice.posted" "dialogue.overheard")
  :tables ("CREATE TABLE IF NOT EXISTS overheard_turns (event_id INTEGER PRIMARY KEY, at TEXT NOT NULL)"
           "CREATE TABLE IF NOT EXISTS working_dialogue (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, channel TEXT NOT NULL, speaker TEXT NOT NULL, kind TEXT NOT NULL, rendered TEXT NOT NULL, tokens INTEGER NOT NULL, at TEXT NOT NULL, reply_to INTEGER)"
           "CREATE INDEX IF NOT EXISTS working_dialogue_audience_idx ON working_dialogue(audience,event_id)")
  :entity (lambda (e) (obj-get (event-payload e) "audience"))
  :reduce #'%reduce-dialogue)

;;; Who the operator is, by name: what their turns and their board posts
;;; are signed with. One setting for every place the name is shown.

(define-setting "operator.name"
  :type :string :default "Operator" :group "Operator"
  :description "The operator's name, as their messages and posts are signed.")

;;; Writing

(defvar *received-turn-hook* nil
  "Registered post-recording seam for inbound message perception; never paid HTTP here.")

(defvar *operator-turn-hooks* '()
  "Functions of (kernel event), called for every turn the operator speaks.")

(defun receive-turn (kernel &key channel audience speaker text origin images camera-images)
  "Record a verified inbound turn. ORIGIN is the attestation from the
channel adapter; it is stored, never inferred from TEXT."
  (let* ((semantic (and (eq t (setting kernel "affect.appraisal.enabled"))
                        (equal audience "operator") (equal "operator" (obj-get origin "principal_type"))))
         (event (append! kernel "turn.received"
                         (obj "channel" channel "audience" audience "speaker" speaker "text" text
                              "origin" (or origin (obj)) "images" images "camera_images" camera-images
                              "semantic_affect" (and semantic t)))))
    (when (and semantic *received-turn-hook*) (funcall *received-turn-hook* kernel event))
    (when (and (equal audience "operator") (equal "operator" (obj-get origin "principal_type")))
      (dolist (hook *operator-turn-hooks*) (ignore-errors (funcall hook kernel event)))
      ;; One-loop stage 1: the chat receptor records the operator's turn on the
      ;; agent's bus (bus.lisp, loaded later), beside the path that still answers it.
      (ignore-errors
        (funcall 'bus-publish kernel "chat" "heard"
                 :observation-id (format nil "turn:~a" (event-id event))
                 :place (or channel "web") :source-tier "household" :wants-attention t
                 :measurement (obj "from_role" "operator"
                                   "images" (length (coerce (or images '()) 'list))
                                   "camera_images" (length (coerce (or camera-images '()) 'list)))
                 :text-ref (format nil "turn:~a" (event-id event)))))
    event))

;; Her own past replies carry a trailing local time ("… · Wed 21:01 EST") when
;; the conversation is sent as messages (the operator, 2026-11-26: stripping the whole
;; stamp from her turns left her "nine o'clock" timeless beside a 24-hour clock,
;; and she reused it 80 minutes later). Trailing, so it teaches no opening habit
;; (Angel); if a reply copies it, exactly that shape is taken off here, and
;; nothing wider, so a reply's own words are never cut (Aria).
;; Specter, 2026-12-06: a copied stamp with a short note of its own after it
;; (" · Sun 2026-12-06 16:20 EST — reply to Aria") went out whole. A short
;; tail on the same line after a full stamp is part of the echo; still only
;; after a stamp that begins with its dot, so nothing else is ever cut.
(defparameter +turn-time-echo+
  "\\s*·\\s*(Sun|Mon|Tue|Wed|Thu|Fri|Sat)( [0-9]{4}-[0-9]{2}-[0-9]{2})? [0-2][0-9]:[0-5][0-9]( [A-Z]{2,5})?(\\s*·\\s*the shared room)?(\\s*[·—–-]\\s*[^\\n·]{1,40})?\\s*$")

;; Aria, 2026-12-06: '... checking. · Sun 2026-16... (message truncated) · Sun
;; 2026-12-06 18:57 EST': a cut-off stamp, an invented truncation note and a
;; real stamp, one after another. A trailing segment that starts like a stamp
;; (a dot, a weekday, a digit) to the line's end is taken off, repeatedly.
(defparameter +turn-time-echo-fragment+
  "\\s*·\\s*(Sun|Mon|Tue|Wed|Thu|Fri|Sat)\\s+[0-9][^\\n]{0,60}$")

(defparameter +structured-silence-scanner+
  (cl-ppcre:create-scanner "^\\s*\\[\\[(?:SILENT|QUIET)(?:\\s*:\\s*([^\\]]*))?\\]\\]\\s*"
                           :case-insensitive-mode t)
  "Place-agnostic structured silence sentinel: [[SILENT]] or [[SILENT: reason]]
(also accepts [[QUIET]] / [[QUIET: reason]]). Bead v3-tbj.")

(defun parse-structured-silence (text)
  "Return (values T reason) when TEXT opens with the structured silence sentinel
[[SILENT]] / [[SILENT: reason]]; otherwise (values NIL NIL). Never matches
ordinary prose."
  (when (stringp text)
    (multiple-value-bind (start end reg-starts reg-ends)
        (cl-ppcre:scan +structured-silence-scanner+ text)
      (declare (ignore end))
      (when start
        (let* ((rs (and (plusp (length reg-starts)) (aref reg-starts 0)))
               (re (and (plusp (length reg-ends)) (aref reg-ends 0)))
               (reason (if (and rs re)
                           (string-trim '(#\Space #\Newline #\Tab) (subseq text rs re))
                           "")))
          (values t reason))))))

(defun strip-turn-time-echo (text)
  "TEXT without copied stamps at its end, however many and however mangled."
  (if (not (stringp text))
      text
      (loop for before = text then after
            for after = (cl-ppcre:regex-replace +turn-time-echo-fragment+
                                                (cl-ppcre:regex-replace +turn-time-echo+ before "") "")
            until (equal after before)
            finally (return after))))

(defun turn-time (kernel iso)
  "ISO as the operator-local stamp her turns carry, the same form as the
operator's own turns: Wed 2026-11-25 21:01 EST (the operator, 2026-11-26: the two forms
differed, and a date-less stamp could not tell this Thursday from last)."
  (local-stamp kernel iso))

(defun %echo-stripped (text)
  "TEXT without a copied turn-time tail, and whether one was cut. The record
says when it was, so how often a reply copies the stamp can be counted
(Angel, v3-3ki: the guard cut silently and left no trace of what it caught)."
  (let ((clean (strip-turn-time-echo text)))
    (values clean (and (stringp text) (string/= clean text) t))))

(defun deliver-reply (kernel &key channel audience text in-reply-to interrupted interim canned)
  (multiple-value-bind (text stripped) (%echo-stripped text)
    (append! kernel "reply.delivered"
             (obj "channel" channel "audience" audience "text" text
                  "in_reply_to" in-reply-to "interrupted" (and interrupted t) "interim" (and interim t)
                  "canned" (and canned t) "time_echo_stripped" stripped)
             :caused-by in-reply-to)))

(defun post-notice (kernel &key channel audience text (importance "normal"))
  ;; A notice is an assistant row too, stamped when read (Angel).
  (multiple-value-bind (text stripped) (%echo-stripped text)
    (append! kernel "notice.posted"
             (obj "channel" channel "audience" audience "text" text "importance" importance
                  "time_echo_stripped" stripped))))

;;; Reading

(defstruct dialogue-row event-id channel speaker kind text tokens at)

(defun dialogue-row-assistant-text (row)
  "Their own words from a reply or notice row, without the synthetic
'[time channel] Me: ' prefix, so an assistant message reads in their own voice
and never teaches the model to echo timestamps."
  (let* ((text (dialogue-row-text row))
         (speaker (dialogue-row-speaker row))
         (prefix (format nil "] ~a: " speaker))
         (mark (search prefix text)))
    (string-trim '(#\Space #\Newline #\Tab)
                 (if mark (subseq text (+ mark (length prefix))) text))))

(defun dialogue-turn-text (kernel event-id)
  "Rendered text for turn EVENT-ID, localized and prefixed with its gap marker
when silence since the previous turn crossed dialogue.gap_marker_hours."
  (let ((row (sql-row (kernel-db kernel)
                      "SELECT audience,speaker,rendered,kind,at FROM working_dialogue WHERE event_id=?1 LIMIT 1"
                      event-id)))
    (when row
      (destructuring-bind (audience speaker rendered kind at) row
        (let ((gap (and (equal kind "turn")
                        (ignore-errors (%gap-marker kernel audience event-id speaker at)))))
          (format nil "~@[~a~]~a" gap (localize-dialogue kernel rendered)))))))

(define-setting "dialogue.gap_marker_hours"
  :type :number :min 1 :max 720 :default 6 :group "Context"
  :description "When someone speaks after at least this many hours of silence, their message is marked with how long it has been.")

(defun %gap-marker (kernel audience id speaker at)
  "\"[it's been N hours since SPEAKER's last message]\" when the previous turn in AUDIENCE is long enough ago, or NIL."
  ;; Overheard speech is not a message to her (Angel, 2026-11-26: a meeting
  ;; marked overheard became the base of the gap, and the gap came out short).
  (let* ((before (sql-value (kernel-db kernel) "SELECT at FROM working_dialogue WHERE audience=?1 AND event_id<?2 AND kind=?3 AND speaker<>?4 ORDER BY event_id DESC LIMIT 1"
                            audience id "turn" +overheard-speaker+))
         (hours (and before (/ (- (parse-iso8601 at) (parse-iso8601 before)) 3600))))
    (when (and hours (>= hours (setting kernel "dialogue.gap_marker_hours")))
      (format nil "[it's been ~a since ~a's last message]~%"
              (if (< hours 48) (format nil "~d hour~:p" (round hours)) (format nil "~d day~:p" (round hours 24)))
              speaker))))

;;; The same words from the same speaker twice within a minute are one row
;;; here: double sends (beads v3-7fn, v3-gjz) left both copies of a turn, and of
;;; the two replies to it, in the dialogue every thought reads (v3-7fn.1).
(defparameter *repeat-row-seconds* 60)

(defun %repeated-row-p (newer channel speaker kind text at)
  "True when a newer row already kept has TEXT's words from the same speaker,
channel and kind within *repeat-row-seconds*; NEWER maps each such key to its time."
  (let* ((close (position #\] text))
         (words (string-trim " " (if close (subseq text (1+ close)) text)))
         (key (format nil "~a|~a|~a|~a" speaker channel kind words))
         (seconds (ignore-errors (parse-iso8601 at)))
         (seen (gethash key newer)))
    (let ((repeat (and seen seconds (<= (- seen seconds) *repeat-row-seconds*))))
      ;; The anchor stays on the kept row, so a run of copies cannot chain on.
      (when (and seconds (not repeat)) (setf (gethash key newer) seconds))
      repeat)))

;;; Bead v3-cm1: bulky system/reminder notices (e.g. a 2,500-char morning-brief
;;; backstop) must not evict operator conversation turns from :dialogue. Compact
;;; long notices to a 1-line hint carrying their event ID, and cap total notice
;;; tokens independently so notices can never crowd out human turns.
(defparameter *notice-reminder-max-chars* 180)
(defparameter *notice-max-chars* 280)
(defparameter *notice-hint-chars* 160)
(defparameter *notice-max-count* 6)

(defun %compact-notice-text (id channel localized)
  "When LOCALIZED is a bulky notice, return a single-line hint preserving the
'[stamp channel] Notice: ' header and event ID; otherwise return LOCALIZED."
  (let* ((marker "] Notice: ")
         (pos (search marker localized))
         (split (if pos (+ pos (length marker)) 0))
         (header (subseq localized 0 split))
         (body (subseq localized split))
         (limit (if (equal channel "reminder") *notice-reminder-max-chars* *notice-max-chars*)))
    (if (<= (length body) limit)
        localized
        (let* ((flat (string-trim '(#\Space #\Newline #\Tab)
                                  (cl-ppcre:regex-replace-all "\\s+" body " ")))
               (cut (min (length flat) *notice-hint-chars*))
               (space (and (< cut (length flat))
                           (position #\Space flat :end cut :from-end t)))
               (end (if (and space (> space 80)) space cut))
               (snippet (subseq flat 0 end)))
          (format nil "~a~a… [notice #~d, ~d chars]" header snippet id (length body))))))

(defun recent-dialogue (kernel audience &key (token-budget 4000) (max-rows 200) before-id exclude-id (compact-notices t))
  "Most recent dialogue visible to AUDIENCE across all channels, oldest first,
fitted to TOKEN-BUDGET. One indexed read of at most MAX-ROWS rows.
When COMPACT-NOTICES is true (default), bulky notices are shortened to a 1-line
hint and capped to their own sub-budget so notices never evict human turns.
When EXCLUDE-ID is given, that single event_id is omitted without hiding newer
rows that arrived after it."
  (let* ((rows (sql-rows (kernel-db kernel)
                         "SELECT event_id,channel,speaker,rendered,tokens,kind,at FROM working_dialogue WHERE audience=?1 AND event_id<?2 ORDER BY event_id DESC LIMIT ?3"
                         audience (or before-id most-positive-fixnum) max-rows))
         (kept '())
         (used 0)
         (notice-used 0)
         (notice-count 0)
         (notice-budget (max 200 (floor token-budget 6)))
         (newer (make-hash-table :test 'equal)))
    (loop for (id channel speaker text tokens kind at) in rows
          for skip-p = (and exclude-id (eql id exclude-id))
          for repeat = (and (not skip-p) (%repeated-row-p newer channel speaker kind text at))
          unless (or skip-p repeat)
          do (let* ((notice-p (and compact-notices (equal kind "notice")))
                    (localized (localize-dialogue kernel text))
                    (final-body (if notice-p
                                    (%compact-notice-text id channel localized)
                                    localized))
                    (gap (and (equal kind "turn") (ignore-errors (%gap-marker kernel audience id speaker at))))
                    (full-text (format nil "~@[~a~]~a" gap final-body))
                    (cost (if (and notice-p (not (eq final-body localized)))
                              (estimate-tokens full-text)
                              (+ tokens (if gap (estimate-tokens gap) 0)))))
               (cond
                 (notice-p
                  ;; Skip notices that exceed their own sub-budget without stopping
                  ;; the scan, so older human turns still fill the remaining budget.
                  (unless (or (>= notice-count *notice-max-count*)
                              (> (+ notice-used cost) notice-budget)
                              (> (+ used cost) token-budget))
                    (incf notice-used cost)
                    (incf notice-count)
                    (incf used cost)
                    (push (make-dialogue-row :event-id id :channel channel :speaker speaker :kind kind :at at
                                             :text full-text :tokens cost)
                          kept)))
                 ((> (+ used cost) token-budget)
                  (return))
                 (t
                  (incf used cost)
                  (push (make-dialogue-row :event-id id :channel channel :speaker speaker :kind kind :at at
                                           :text full-text :tokens cost)
                        kept)))))
    (values kept used)))
