(in-package #:pai-v3.mind)

;;; Audience-general scene summaries (bead v3-whh / Stage 2 doorway cards).
;;;
;;; A scene is any coherent stretch of experience for an audience:
;;; - kind = "conversation": a finished exchange where the other party actually
;;;   spoke (non-overheard "turn" rows + direct "reply" rows — never one-way
;;;   proactive notices), summarized once off the hot path after silence crosses
;;;   dialogue.scene_break_minutes.
;;; - kind = "between": what happened during a quiet stretch after a conversation
;;;   (or an independent stretch of notices, research, coding, writing, rumination
;;;   or system-1 work with no prior conversation), summarized off the hot path
;;;   from full un-truncated notices and recorded thought conclusions (never raw
;;;   prompt reasons, never clipped partial strings).
;;;
;;; Paid summaries are stored as scene.summarized events and projected into
;;; scene_summaries so rebuilds never re-pay and hot-path context assembly reads
;;; one indexed row in < 1 ms.

(define-setting "scene.summary_debounce_minutes"
  :type :integer :min 0 :max 240 :default 10 :group "Context"
  :description "Minimum minutes between refreshes of a between-scenes summary unless a new proactive notice was sent.")

(define-setting "scene.summary_daily_usd"
  :type :number :min 0 :max 100 :default 0.25d0 :group "Context"
  :description "Most scene summarization may spend in a UTC day (on its own scenes lane, separate from episode sealing).")

;;; Holding what you joined (open-threads.lisp): the same call names what she
;;; is in the middle of

(defparameter +open-threads-instruction+
  "After the recap, on a new line, write OPEN: and then each thread this conversation left open where I have a part, one per line starting with \"- \", in this form:
- <the thread, first person, naming who else is in it> || my part: <what only I will do in it> || where: <where it stands> || next: <me, or the name of whoever acts next> || link: <the kind and id of the shared thing if one was named, such as game 1f4bkz1zx or thread 081fdf52, else none>
A thread is mine only when I have a part in it that nobody else will do: playing in it, or having said I would do something in it. Talking about something, commenting on it or watching it is not a part: leave those out. An open question is not a thread. If there is none, write OPEN: none.")

(define-event-type "scene.summarized"
  :schema (("audience" :string)
           ("kind" :string)
           ("first_event_id" :integer)
           ("last_event_id" :integer)
           ("from_at" :string)
           ("to_at" :string)
           ("turns" :integer)
           ("text" :string)
           ("model" :string :optional)))

(define-projection "scene_summaries"
  :kind :inline
  :consumes ("scene.summarized")
  :tables ("CREATE TABLE IF NOT EXISTS scene_summaries (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, kind TEXT NOT NULL, first_event_id INTEGER NOT NULL, last_event_id INTEGER NOT NULL, from_at TEXT NOT NULL, to_at TEXT NOT NULL, turns INTEGER NOT NULL, text TEXT NOT NULL, tokens INTEGER NOT NULL, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS scene_summaries_lookup_idx ON scene_summaries(audience,kind,last_event_id)")
  :entity (lambda (e) (obj-get (event-payload e) "audience"))
  :reduce (lambda (db e)
            (let* ((p (event-payload e))
                   (text (or (obj-get p "text") "")))
              (sql-exec db "INSERT INTO scene_summaries(event_id,audience,kind,first_event_id,last_event_id,from_at,to_at,turns,text,tokens,at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11)"
                        (event-id e) (obj-get p "audience") (obj-get p "kind")
                        (obj-get p "first_event_id") (obj-get p "last_event_id")
                        (obj-get p "from_at") (obj-get p "to_at")
                        (obj-get p "turns") text (estimate-tokens text) (event-at e)))))

;;; Reading scene summaries (all indexed + LIMIT)

(defun %episode-synopsis-text (content)
  "Extract the clean first-person synopsis paragraph from a sealed episode memory."
  (when (and (stringp content) (plusp (length content)))
    (let* ((cuts (remove nil (list (search (format nil "~%Still open:") content)
                                   (search (format nil "~%Cues:") content)
                                   (search (format nil "~%(Conversation of ") content)
                                   (search (format nil "~%(Fleet exchange of ") content))))
           (end (if cuts (reduce #'min cuts) (length content)))
           (clean (string-trim '(#\Space #\Newline #\Tab) (subseq content 0 end))))
      (when (plusp (length clean)) clean))))

(defun scene-summary-for (kernel audience kind first-id last-id)
  "Most recent scene summary row (text from-at to-at turns first-id last-id at)
for AUDIENCE and KIND overlapping FIRST-ID..LAST-ID, or NIL. For kind=\"conversation\",
falls back to a sealed memory_episodes synopsis covering that span if present."
  (or (sql-row (kernel-db kernel)
               "SELECT text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 AND kind=?2 AND last_event_id>=?3 AND first_event_id<=?4 ORDER BY last_event_id DESC LIMIT 1"
               audience kind first-id last-id)
      (when (string= kind "conversation")
        (let ((ep (ignore-errors
                    (sql-row (kernel-db kernel)
                             "SELECT m.content,e.at,e.turns,e.first_event_id,e.last_event_id FROM memory_episodes e JOIN memory_nodes m ON m.id=e.memory_id WHERE e.audience=?1 AND e.last_event_id>=?2 AND e.first_event_id<=?3 ORDER BY e.last_event_id DESC LIMIT 1"
                             audience first-id last-id))))
          (when ep
            (let ((syn (%episode-synopsis-text (first ep))))
              (when syn
                (list syn (second ep) (second ep) (third ep) (fourth ep) (fifth ep) (second ep)))))))))

(defun scene-summary-between (kernel audience after-id &optional before-at)
  "Most recent kind=\"between\" scene summary anchored at AFTER-ID (0 for an
independent stretch with no prior conversation), optionally bounded by BEFORE-AT."
  (if before-at
      (sql-row (kernel-db kernel)
               "SELECT text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 AND kind='between' AND first_event_id=?2 AND to_at<=?3 ORDER BY last_event_id DESC LIMIT 1"
               audience after-id before-at)
      (sql-row (kernel-db kernel)
               "SELECT text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 AND kind='between' AND first_event_id=?2 ORDER BY last_event_id DESC LIMIT 1"
               audience after-id)))

(defun latest-scene-summary (kernel audience &optional (kind "conversation"))
  "Most recent scene summary row for AUDIENCE and KIND, or NIL."
  (sql-row (kernel-db kernel)
           "SELECT text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 AND kind=?2 ORDER BY last_event_id DESC LIMIT 1"
           audience kind))

(defun recent-scene-summaries (kernel audience &key kind (limit 5))
  "Up to LIMIT newest scene summaries for AUDIENCE (optionally filtered by KIND)."
  (if kind
      (sql-rows (kernel-db kernel)
                "SELECT kind,text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 AND kind=?2 ORDER BY last_event_id DESC LIMIT ?3"
                audience kind limit)
      (sql-rows (kernel-db kernel)
                "SELECT kind,text,from_at,to_at,turns,first_event_id,last_event_id,at FROM scene_summaries WHERE audience=?1 ORDER BY last_event_id DESC LIMIT ?2"
                audience limit)))

;;; Conversation-break detection (shared by periodic summarizer & doorway card)

(defun %scene-gap-activity (kernel audience from-at to-at &key (exclude 0) (limit 24) any-audience)
  "Non-mechanical top-level ended thoughts for AUDIENCE in (FROM-AT, TO-AT).
Returns (values substantive-rows any-ended-p), where SUBSTANTIVE-ROWS carry
non-empty, non-bare-status recorded conclusions (never hollow stubs). With
ANY-AUDIENCE, thoughts of every audience count: she moved on to something,
wherever it was."
  (let* ((rows (if any-audience
                   (sql-rows (kernel-db kernel)
                             "SELECT t.id,t.reason,coalesce(nullif(s.conclusion,''),t.outcome),t.status,t.updated_at FROM thoughts t LEFT JOIN self_activity s ON s.thought_id=t.id WHERE t.status='ended' AND t.updated_at>?1 AND t.updated_at<=?2 AND t.id<>?3 AND t.parent_id IS NULL ORDER BY t.updated_at ASC LIMIT ?4"
                             from-at to-at exclude limit)
                   (sql-rows (kernel-db kernel)
                             "SELECT t.id,t.reason,coalesce(nullif(s.conclusion,''),t.outcome),t.status,t.updated_at FROM thoughts t LEFT JOIN self_activity s ON s.thought_id=t.id WHERE t.status='ended' AND t.updated_at>?1 AND t.updated_at<=?2 AND t.audience=?3 AND t.id<>?4 AND t.parent_id IS NULL ORDER BY t.updated_at ASC LIMIT ?5"
                             from-at to-at audience exclude limit)))
         (real (remove-if (lambda (r) (%mechanical-activity-p (second r))) rows))
         (substantive (remove-if-not #'%doing-substance real)))
    (values substantive (not (null real)))))

(defun %find-conversation-doorway (kernel audience chron current-at &key (exclude-thought-id 0))
  "Find the most recent real scene break across CHRON (oldest-first dialogue rows)
and CURRENT-AT. Conversations are strictly stretches where the other party spoke
(non-overheard kind=\"turn\" rows plus their direct replies); proactive notices
never open or close a conversation and are returned separately in NOTICES-BETWEEN.
Returns (values closed-convo notices-between current gap-seconds convo-end-at next-at),
or NIL when continuous."
  (let ((break-min (setting kernel "dialogue.scene_break_minutes"))
        (gap-hours (setting kernel "dialogue.gap_marker_hours")))
    (when (and (plusp break-min) chron)
      (let ((break-sec (* break-min 60))
            (long-sec (* gap-hours 3600))
            (convo-start nil)
            (convo-end nil)
            (convo-last-at nil)
            (lead-notice-at nil)
            (best nil))
        (flet ((qualifies (from-at to-at)
                 (when (and from-at to-at)
                   (let* ((t1 (ignore-errors (parse-iso8601 from-at)))
                          (t2 (ignore-errors (parse-iso8601 to-at)))
                          (gap (and t1 t2 (- t2 t1))))
                     (when (and gap (>= gap break-sec))
                       (multiple-value-bind (substantive any-ended)
                           ;; Any audience: a room scene closes when she has gone on to
                           ;; forum or private thoughts, not hours later (Gemini, 12-11).
                           (%scene-gap-activity kernel audience from-at to-at :exclude exclude-thought-id
                                                                              :any-audience t)
                         (declare (ignore substantive))
                         (when (or any-ended (>= gap long-sec))
                           gap)))))))
          (loop for row in chron
                for idx from 0
                for kind = (dialogue-row-kind row)
                for at = (dialogue-row-at row)
                for overheard = (equal (dialogue-row-speaker row) +overheard-speaker+)
                do (cond
                     ((and (not overheard) (equal kind "turn"))
                      (if (and convo-start convo-last-at at)
                          (let ((gap (qualifies convo-last-at at)))
                            (if gap
                                (progn
                                  (setf best (list convo-start convo-end idx gap convo-last-at at))
                                  (setf convo-start idx convo-end (1+ idx) convo-last-at at))
                                (setf convo-end (1+ idx) convo-last-at at)))
                          (progn
                            ;; Leading proactive notices before the first operator turn in CHRON.
                            (when (and (null convo-start) lead-notice-at at)
                              (let ((gap (qualifies lead-notice-at at)))
                                (when gap
                                  (setf best (list nil 0 idx gap lead-notice-at at)))))
                            (setf convo-start idx convo-end (1+ idx) convo-last-at at))))
                     ((and (equal kind "reply") convo-start at)
                      (setf convo-end (1+ idx) convo-last-at at))
                     ((and (equal kind "notice") (null convo-start) at)
                      (setf lead-notice-at at))))
          ;; Check break right before CURRENT-AT (incoming turn or current clock).
          (cond
            ((and convo-start convo-last-at current-at)
             (let ((gap (qualifies convo-last-at current-at)))
               (when gap
                 (setf best (list convo-start convo-end (length chron) gap convo-last-at current-at)))))
            ;; Notices-only stretch with zero prior operator/peer turns in CHRON.
            ((and (null convo-start) current-at)
             (let* ((notices (remove-if-not (lambda (r) (equal (dialogue-row-kind r) "notice")) chron))
                    (last-notice (car (last notices)))
                    (last-at (and last-notice (dialogue-row-at last-notice)))
                    (gap (and last-at (qualifies last-at current-at))))
               (when gap
                 (return-from %find-conversation-doorway
                   (values nil notices nil gap last-at current-at)))))))
        (when best
          (destructuring-bind (c-start c-end cur-start gap end-at next-at) best
            (let ((closed (when c-start (subseq chron c-start c-end)))
                  (notices (remove-if-not (lambda (r) (equal (dialogue-row-kind r) "notice"))
                                          (subseq chron (or c-end 0) cur-start)))
                  (current (subseq chron cur-start)))
              (values closed notices current gap end-at next-at))))))))

;;; Prompt builders for the small-model summarizer

(defun %conversation-summary-messages (kernel rows audience)
  "Build compact system+user messages asking the summary model for 2-4 coherent
first-person sentences recapping a finished conversation."
  (let* ((limit (setting kernel "summary.max_input_tokens"))
         (used 0)
         (lines '()))
    (dolist (row rows)
      (unless (equal (dialogue-row-speaker row) +overheard-speaker+)
        (let* ((line (localize-dialogue kernel (dialogue-row-text row)))
               (toks (estimate-tokens line)))
          (when (<= (+ used toks) limit)
            (incf used toks)
            (push line lines)))))
    (list (obj "role" "system"
               "content" (format nil "You write a brief first-person recap of a finished conversation (~:[with ~a~;with the operator~]) so you can pick up naturally when you next talk. Write 2 to 4 plain sentences of coherent prose in the first person ('I', naming the other person), strictly in past tense throughout — any intention or plan you held then is past too (e.g. 'I meant to greet them in the morning', never present-tense 'I want to'). Keep the concrete topics, decisions, commitments, and anything left open. Never invent details that were not in the conversation, and never include event IDs or raw timestamps. ~a"
                                 (equal audience "operator") audience +open-threads-instruction+))
          (obj "role" "user"
               "content" (format nil "Finished conversation:~%~{~a~^~%~}~%~%Write the brief first-person recap."
                                 (nreverse lines))))))

(defun %between-summary-messages (kernel notices doings audience)
  "Build system+user messages asking the summary model for 2-4 coherent first-person
sentences recapping proactive notices sent and independent work/thoughts completed
during a quiet stretch (never raw prompt reasons)."
  (let ((notice-lines
          (loop for r in (if (> (length notices) 10) (last notices 10) notices)
                for stamp = (or (and (dialogue-row-at r) (ignore-errors (local-stamp kernel (dialogue-row-at r)))) "")
                for body = (strip-turn-time-echo (dialogue-row-assistant-text r))
                when (plusp (length body))
                collect (format nil "- [~a] ~a" stamp body)))
        (doing-lines
          (loop for r in (if (> (length doings) 20) (last doings 20) doings)
                for kind = (cdr (find-if (lambda (k) (eql 0 (search (car k) (or (second r) "")))) +activity-kinds+))
                for stamp = (or (and (fifth r) (ignore-errors (local-stamp kernel (fifth r)))) "")
                for substance = (%doing-substance r)
                when substance
                collect (format nil "- [~a]~@[ (~a)~] ~a"
                                stamp kind (localize-utc-times kernel substance (fifth r))))))
    (list (obj "role" "system"
               "content" (format nil "You write a brief first-person recap of what happened during a quiet stretch (~:[regarding ~a~;between conversations with the operator~]): notes you actually sent them, and independent work you did on your own (research, coding, writing, rumination, or observations). Write 2 to 4 plain sentences of coherent prose in the first person, strictly in past tense throughout — any intention or plan you held then is past too. Clearly separate notes you actually sent them (including how many and their real substance) from work you did on your own (which you did NOT tell them out loud unless a note says so). Stick strictly to the recorded facts; never invent specifics, and never include thought or event IDs."
                                 (equal audience "operator") audience))
          (obj "role" "user"
               "content" (with-output-to-string (s)
                           (when notice-lines
                             (format s "Notes I actually sent (~d):~%~{~a~^~%~}" (length notice-lines) notice-lines))
                           (when (and notice-lines doing-lines)
                             (format s "~%~%"))
                           (when doing-lines
                             (format s "Independent work and thoughts I completed on my own (~d):~%~{~a~^~%~}"
                                     (length doing-lines) doing-lines))
                           (format s "~%~%Write the brief first-person recap."))))))

;;; Finding pending scene summary work (bounded to the recent window — never backfills ancient history)

(defun %pending-scene-conversation (kernel audience)
  "Return (closed-convo from-at to-at) if AUDIENCE's most recently closed conversation
in the recent dialogue window has not yet been summarized, else NIL."
  (let* ((chron (recent-dialogue kernel audience
                                 :token-budget (* 2 (setting kernel "summary.keep_recent_tokens"))))
         (now-iso (now-iso8601)))
    (multiple-value-bind (closed notices current gap end-at next-at)
        (%find-conversation-doorway kernel audience chron now-iso)
      (declare (ignore notices current gap next-at))
      (when closed
        (let ((first-id (dialogue-row-event-id (first closed)))
              (last-id (dialogue-row-event-id (car (last closed)))))
          (unless (scene-summary-for kernel audience "conversation" first-id last-id)
            (list closed (dialogue-row-at (first closed)) (or end-at (dialogue-row-at (car (last closed)))))))))))

(defun %pending-scene-between (kernel audience)
  "Return (after-id from-at to-at through-id notices doings) if AUDIENCE has new
notices or substantive ended thoughts in its latest quiet stretch needing a
kind=\"between\" summary, else NIL."
  (let* ((chron (recent-dialogue kernel audience
                                 :token-budget (* 2 (setting kernel "summary.keep_recent_tokens"))))
         (now-iso (now-iso8601))
         (debounce-sec (* 60 (setting kernel "scene.summary_debounce_minutes"))))
    (multiple-value-bind (closed notices current gap end-at next-at)
        (%find-conversation-doorway kernel audience chron now-iso)
      (declare (ignore gap))
      (let* ((after-id (if closed (dialogue-row-event-id (car (last closed))) 0))
             (from-at (cond (closed end-at)
                            (notices (dialogue-row-at (first notices)))
                            (t (iso8601 (- (now) (* 3600 (setting kernel "context.activity_hours")))))))
             (to-at (if current (or next-at now-iso) now-iso))
             (have-window (or closed notices (null chron))))
        (when have-window
          (multiple-value-bind (doings any-ended)
              (%scene-gap-activity kernel audience from-at to-at :limit 24)
            (declare (ignore any-ended))
            ;; Require at least one notice or substantive doing to summarize.
            (when (or notices doings)
              (let* ((max-notice-id (if notices (dialogue-row-event-id (car (last notices))) 0))
                     (max-doing-id (if doings (first (car (last doings))) 0))
                     (through-id (max max-notice-id max-doing-id))
                     (existing (scene-summary-between kernel audience after-id (when current to-at)))
                     (covered-id (if existing (sixth existing) 0))
                     (last-written (and existing (ignore-errors (parse-iso8601 (seventh existing)))))
                     (new-notice-p (> max-notice-id covered-id)))
                (when (and (> through-id covered-id)
                           (or (null existing)
                               new-notice-p
                               (null last-written)
                               (>= (- (now) last-written) debounce-sec)))
                  (list after-id from-at to-at through-id notices doings))))))))))

;;; Background handler + periodic registration

(defun summarize-scene (kernel work)
  "Summarize one finished conversation or quiet stretch for WORK's payload
(\"audience\" and \"kind\"), storing the paid result as scene.summarized."
  (let* ((p (getf work :payload))
         (audience (or (obj-get p "audience") "operator"))
         (kind (or (obj-get p "kind") "conversation")))
    (cond
      ((string= kind "conversation")
       (let ((pending (%pending-scene-conversation kernel audience)))
         (when pending
           (destructuring-bind (closed from-at to-at) pending
             (let* ((profile (profile-for kernel "summary"))
                    (reply (complete kernel profile (%conversation-summary-messages kernel closed audience)
                                     :work-id (getf work :id) :lane "scenes"))
                    (raw (string-trim '(#\Space #\Newline #\Tab) (obj-get reply "content" ""))))
               (multiple-value-bind (text open found) (split-recap-and-open raw)
               (when (zerop (length text))
                 (error 'handler-failure :class :model :reason "the model returned an empty scene summary"))
               (append! kernel "scene.summarized"
                        (obj "audience" audience "kind" "conversation"
                             "first_event_id" (dialogue-row-event-id (first closed))
                             "last_event_id" (dialogue-row-event-id (car (last closed)))
                             "from_at" (or from-at (now-iso8601)) "to_at" (or to-at (now-iso8601))
                             "turns" (length closed) "text" text
                             "model" (provider-profile-model profile)))
               ;; What she is in the middle of, from the same call (open-threads.lisp).
               (when found
                 (record-open-threads kernel audience (dialogue-row-event-id (car (last closed))) open))
               (obj "kind" "conversation" "last_event_id" (dialogue-row-event-id (car (last closed))))))))))
      ((string= kind "between")
       (let ((pending (%pending-scene-between kernel audience)))
         (when pending
           (destructuring-bind (after-id from-at to-at through-id notices doings) pending
             (let* ((profile (profile-for kernel "summary"))
                    (reply (complete kernel profile (%between-summary-messages kernel notices doings audience)
                                     :work-id (getf work :id) :lane "scenes"))
                    (text (string-trim '(#\Space #\Newline #\Tab) (obj-get reply "content" ""))))
               (when (zerop (length text))
                 (error 'handler-failure :class :model :reason "the model returned an empty between-scenes summary"))
               (append! kernel "scene.summarized"
                        (obj "audience" audience "kind" "between"
                             "first_event_id" after-id "last_event_id" through-id
                             "from_at" (or from-at (now-iso8601)) "to_at" (or to-at (now-iso8601))
                             "turns" (+ (length notices) (length doings)) "text" text
                             "model" (provider-profile-model profile)))
               (obj "kind" "between" "last_event_id" through-id)))))))))

(define-handler "scene.summarize" :run #'summarize-scene :paid t :estimate-microusd 3000)

(defun request-scene-summaries (kernel)
  "Queue off-hot-path scene summaries for every active audience (operator, peers,
and independent quiet stretches) when dialogue.scene_break_minutes > 0 and within
scene.summary_daily_usd on the dedicated scenes lane."
  (when (and (plusp (setting kernel "dialogue.scene_break_minutes"))
             (< (spent-today kernel "scenes") (* 1000000 (setting kernel "scene.summary_daily_usd"))))
    (let* ((spoken (mapcar #'first (sql-rows (kernel-db kernel)
                                             "SELECT audience FROM summary_audiences WHERE kind=?1 LIMIT 256"
                                             "spoken")))
           (audiences (adjoin "operator" spoken :test #'equal)))
      (dolist (audience audiences)
        (let ((conv-entity (format nil "~a:conversation" audience))
              (between-entity (format nil "~a:between" audience)))
          (when (and (not (work-pending-p kernel "scene.summarize" conv-entity))
                     (%pending-scene-conversation kernel audience))
            (request-work kernel "scene.summarize" conv-entity
                          (obj "audience" audience "kind" "conversation")
                          :priority :maintenance))
          (when (and (not (work-pending-p kernel "scene.summarize" between-entity))
                     (%pending-scene-between kernel audience))
            (request-work kernel "scene.summarize" between-entity
                          (obj "audience" audience "kind" "between")
                          :priority :maintenance)))))))

(pushnew 'request-scene-summaries *periodic-hooks*)
