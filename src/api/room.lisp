(in-package #:pai-v3.api)

;;; The shared room (Phase D, bead v3-baw.4.3; docs/design/shared-room.md).
;;; One pAI instance, in its own container, serves the crew's shared room: it
;;; holds who is present, the notes left in it, and what is said there, and
;;; nothing of anyone's body. Every request is a fleet-signed request from a
;;; member's kernel, so the caller's identity comes from verified headers.
;;; Every agent carries this code; only the instance with room.serve on
;;; answers /room/*.
;;;
;;; - Presence: a member joins and leaves, and says she is still here every
;;;   minute or so. One who stops saying so is shown as gone, not frozen.
;;; - Notes persist with no one present: the mailbox half of the operator's
;;;   answer (2026-11-27). A note is its author's words.
;;; - What is said reaches only those present at that moment, pushed to
;;;   their kernels as it is said. It is recorded with who was present, and
;;;   nothing ever serves a past line again: someone who comes in later finds
;;;   notes, not a transcript. "Not a transcript" is a rule about reading, not
;;;   a retention setting.

(define-setting "room.serve"
  :type :boolean :default :false :group "Shared room"
  :description "This instance is the crew's shared room: it answers signed /room/* requests from fleet peers. Off on every agent.")
(define-setting "room.name"
  :type :string :default "the shared room" :group "Shared room"
  :description "What the room is called in what members perceive.")
(define-setting "room.gone_after_seconds"
  :type :integer :min 30 :max 3600 :default 180 :group "Shared room"
  :description "A present member who has not said she is still here for this long is shown as gone.")
(define-setting "room.weather_lat"
  :type :string :default "" :group "Shared room"
  :description "Optional regional latitude for ambient window weather on the room service (blank disables; falls back to PAI_ROOM_WEATHER_LAT).")
(define-setting "room.weather_lon"
  :type :string :default "" :group "Shared room"
  :description "Optional regional longitude for ambient window weather on the room service (blank disables; falls back to PAI_ROOM_WEATHER_LON).")
(define-setting "room.weather_refresh_minutes"
  :type :integer :min 15 :max 180 :default 45 :group "Shared room"
  :description "How often the room service refreshes regional weather (in minutes; fails quietly when offline).")

(defparameter *room-say-most* 4000 "Longest thing said at once, in characters.")
(defparameter *room-note-most* 4000 "Longest note, in characters.")
(defparameter *room-notes-most* 200 "Most notes the room keeps lying about; the oldest go first.")

(define-event-type "room.joined" :schema (("member" :string) ("name" :string)))
(define-event-type "room.left" :schema (("member" :string) ("why" :string)))
(define-event-type "room.here" :schema (("member" :string)))
(define-event-type "room.said"
  :schema (("speaker" :string) ("name" :string) ("text" :string) ("present" :array)))
(define-event-type "room.note.left"
  :schema (("note_id" :string) ("author" :string) ("name" :string) ("text" :string) ("spot" :string :optional)))
(define-event-type "room.note.taken" :schema (("note_id" :string) ("by" :string)))

(define-projection "room"
  :kind :inline
  :consumes ("room.joined" "room.left" "room.here" "room.said" "room.note.left" "room.note.taken")
  :tables ("CREATE TABLE IF NOT EXISTS room_presence (member TEXT PRIMARY KEY, name TEXT NOT NULL, since TEXT NOT NULL, seen_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS room_presence_seen_idx ON room_presence(seen_at)"
           "CREATE INDEX IF NOT EXISTS room_presence_since_idx ON room_presence(since)"
           ;; What was said, with who was present: kept so a restart cannot lose
           ;; the presence rule, and read only to enforce it. No route serves it.
           "CREATE TABLE IF NOT EXISTS room_said (event_id INTEGER PRIMARY KEY, speaker TEXT NOT NULL, present TEXT NOT NULL, at TEXT NOT NULL)"
           "CREATE TABLE IF NOT EXISTS room_notes (note_id TEXT PRIMARY KEY, author TEXT NOT NULL, name TEXT NOT NULL, text TEXT NOT NULL, spot TEXT, at TEXT NOT NULL, taken_at TEXT, taken_by TEXT)"
           "CREATE INDEX IF NOT EXISTS room_notes_open_idx ON room_notes(taken_at,at)")
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (type (event-type e)))
      (flet ((f (k) (%given (obj-get p k))))
        (cond
          ((string= type "room.joined")
           (sql-exec db "INSERT INTO room_presence(member,name,since,seen_at) VALUES(?1,?2,?3,?3) ON CONFLICT(member) DO UPDATE SET name=excluded.name,seen_at=excluded.seen_at"
                     (f "member") (f "name") (event-at e)))
          ((string= type "room.left")
           (sql-exec db "DELETE FROM room_presence WHERE member=?1" (f "member")))
          ((string= type "room.here")
           (sql-exec db "UPDATE room_presence SET seen_at=?2 WHERE member=?1" (f "member") (event-at e)))
          ((string= type "room.said")
           ;; The words are on the event, the speaker's own; the projection keeps
           ;; only who heard them.
           (sql-exec db "INSERT OR IGNORE INTO room_said(event_id,speaker,present,at) VALUES(?1,?2,?3,?4)"
                     (event-id e) (f "speaker") (json-encode (or (f "present") '())) (event-at e)))
          ((string= type "room.note.left")
           (sql-exec db "INSERT OR IGNORE INTO room_notes(note_id,author,name,text,spot,at) VALUES(?1,?2,?3,?4,?5,?6)"
                     (f "note_id") (f "author") (f "name") (f "text") (f "spot") (event-at e)))
          ((string= type "room.note.taken")
           (sql-exec db "UPDATE room_notes SET taken_at=?2,taken_by=?3 WHERE note_id=?1 AND taken_at IS NULL"
                     (f "note_id") (event-at e) (f "by"))))))))

(define-condition room-error (error) ((reason :initarg :reason :reader room-error-reason))
  (:report (lambda (c s) (write-string (room-error-reason c) s))))
(defun %room-refuse (fmt &rest args) (error 'room-error :reason (apply #'format nil fmt args)))

;;; Who is here

(defun room-present (kernel)
  "Members present now, as (member name since), oldest arrival first."
  (sql-rows (kernel-db kernel) "SELECT member,name,since FROM room_presence ORDER BY since LIMIT 50"))

(defun room-present-p (kernel member)
  (and (sql-value (kernel-db kernel) "SELECT 1 FROM room_presence WHERE member=?1 LIMIT 1" member) t))

(defparameter +room-operator+ "operator"
  "The member id of the operator, in the room through his own signed-in page.")

(defvar *room-member-bodies-lock* (bt:make-lock "room-member-bodies"))
(defvar *room-member-bodies* (make-hash-table :test #'equal)
  "Ephemeral RAM cache of each present peer's last fetched public body object.")
(defvar *room-rendered-bodies-lock* (bt:make-lock "room-rendered-bodies"))
(defvar *room-rendered-bodies* (make-hash-table :test #'equal)
  "Ephemeral RAM cache of what the 3D room view actually drew per present resident:
member -> hash-table of spot, posture, x, z, facing, at. Zero ledger writes.")
(defvar *room-nearness-lock* (bt:make-lock "room-nearness"))
(defvar *room-nearness-state* (make-hash-table :test #'equal)
  "Ephemeral RAM cache of last nearness band per ordered pair (observer . other) -> band string.")

(defun %room-clear-nearness (member)
  (bt:with-lock-held (*room-nearness-lock*)
    (let ((drop '()))
      (maphash (lambda (k v)
                 (declare (ignore v))
                 (when (and (consp k) (or (equal (car k) member) (equal (cdr k) member)))
                   (push k drop)))
               *room-nearness-state*)
      (dolist (k drop) (remhash k *room-nearness-state*)))))
(defvar *room-operator-body-lock* (bt:make-lock "room-operator-body"))
(defvar *room-operator-body* nil
  "Plist (:spot :x :z :facing :posture :gaze) for the operator's live room pose.")
(defvar *room-operator-avatar-path* nil
  "Optional override path for operator-avatar.vrm (test seam).")
(defvar *room-pin-json-max-bytes* (* 6 1024 1024)
  "Largest JSON upload body accepted by /api/room/pin (6 MB).")

(defun %room-member-name (kernel member)
  (if (equal member +room-operator+)
      (let ((n (setting kernel "operator.name"))) (if (plusp (length n)) n "the operator"))
      (or (second (fleet-peer kernel member)) member)))

(defun room-join (kernel member)
  "MEMBER, a fleet peer, comes in. Joining again while present is a no-op."
  (unless (room-present-p kernel member)
    (append! kernel "room.joined" (obj "member" member "name" (%room-member-name kernel member)))
    (%room-arrival kernel member "arrived"))
  (room-state kernel member))

(defun room-leave (kernel member &key (why "left"))
  (when (room-present-p kernel member)
    (if (equal member +room-operator+)
        (bt:with-lock-held (*room-operator-body-lock*) (setf *room-operator-body* nil))
        (progn
          (bt:with-lock-held (*room-member-bodies-lock*) (remhash member *room-member-bodies*))
          (bt:with-lock-held (*room-rendered-bodies-lock*) (remhash member *room-rendered-bodies*))
          (%room-release-slot member)))
    (%room-clear-nearness member)
    (append! kernel "room.left" (obj "member" member "why" why))
    (%room-arrival kernel member "left"))
  (obj "status" "left"))

(defun room-here (kernel member)
  "MEMBER says she is still here. One who has gone must join again."
  (if (room-present-p kernel member)
      (progn (append! kernel "room.here" (obj "member" member)) (obj "status" "here"))
      (%room-refuse "You are not in ~a; join first." (setting kernel "room.name"))))

(defun room-sweep (kernel)
  "Members not heard from for room.gone_after_seconds are shown as gone: a
kernel that stopped answering leaves no frozen body behind."
  (when (eq t (setting kernel "room.serve"))
    (let ((cutoff (iso8601 (- (now) (setting kernel "room.gone_after_seconds")))))
      (dolist (row (sql-rows (kernel-db kernel) "SELECT member FROM room_presence WHERE seen_at<?1 LIMIT 50" cutoff))
        (bt:with-lock-held (*room-member-bodies-lock*) (remhash (first row) *room-member-bodies*))
        (bt:with-lock-held (*room-rendered-bodies-lock*) (remhash (first row) *room-rendered-bodies*))
        (%room-release-slot (first row))
        (%room-clear-nearness (first row))
        (append! kernel "room.left" (obj "member" (first row) "why" "gone"))
        (%room-arrival kernel (first row) "left")))))

(pushnew 'room-sweep *periodic-hooks*)

;;; What is said

(defvar *room-deliver*
  (lambda (kernel member payload)
    (if (equal member +room-operator+)
        ;; The operator's page, over the stream every signed-in page reads.
        (let ((agent (and (boundp '*agent*) (symbol-value '*agent*))))
          (when agent (broadcast agent "room" payload)))
        (let ((peer (fleet-peer kernel member)))
          (when peer (%fleet-http kernel (third peer) "/room/heard" payload :peer-id member :read-timeout 10)))))
  "(lambda (kernel member payload)): push one thing heard or seen to MEMBER.")

(define-setting "room.speech_jitter_seconds"
  :type :integer :min 0 :max 30 :default 0 :group "Shared room"
  :description "Speech reaches each agent after a random delay of up to this many seconds (0: immediate, default now that room.floor_claim coordinates replies).")

(defun %room-deliver-logged (deliver kernel member payload)
  (handler-case
      (values t (funcall deliver kernel member payload))
    (error (e)
      (format *error-output* "~&room: deliver ~a to ~a failed: ~a~%"
              (or (obj-get payload "kind") "event") member e)
      (finish-output *error-output*)
      (values nil nil))))

(defun %room-tell (kernel members payload)
  "Push PAYLOAD to each of MEMBERS; returns those it reached. Best effort,
never queued: a member who cannot be reached simply misses it (logged to stderr).
When room.speech_jitter_seconds is positive, speech reaches each agent after a
random delay on its own thread; with 0 (default), delivery is immediate."
  (let ((jitter (or (ignore-errors (setting kernel "room.speech_jitter_seconds")) 0)))
    (loop for m in members
          when (if (and (plusp jitter) (equal (obj-get payload "kind") "said") (not (equal m +room-operator+)))
                   ;; M is rebound per member: LOOP reuses one binding, and a thread
                   ;; closing over it would see only the last member (2026-11-30:
                   ;; every line went to Angel three times, and to no one else).
                   (let ((member m) (delay (/ (random (* 1000 jitter)) 1000.0)) (deliver *room-deliver*))
                     (bt:make-thread (lambda () (sleep delay) (%room-deliver-logged deliver kernel member payload))
                                     :name "room-speech")
                     t)
                   (%room-deliver-logged *room-deliver* kernel m payload))
            collect m)))

(defun %room-arrival (kernel member kind)
  "Everyone present is told who came in or went out: no one is ever in the
room unseen, the operator included (the operator, 2026-11-27)."
  (%room-tell kernel (remove member (mapcar #'first (room-present kernel)) :test #'string=)
              (obj "kind" kind "room" (setting kernel "room.name") "member" member
                   "name" (%room-member-name kernel member) "at" (now-iso8601))))

(define-setting "room.floor_claim"
  :type :boolean :default t :group "Shared room"
  :description "One answer per line: the first member to answer a line in the room holds it, and another's answer to the same line is not said (she is told who has it). A line that names someone is held for her for room.floor_hold_seconds. Everyone still hears every line.")
(define-setting "room.floor_hold_seconds"
  :type :integer :min 0 :max 600 :default 60 :group "Shared room"
  :description "How long a line that names a member in the room is held for her to answer first. 0: no hold.")
(define-setting "room.everyone_gap_seconds"
  :type :integer :min 0 :max 120 :default 8 :group "Shared room"
  :description "When the operator speaks to everyone, each member may answer; the answers are said one after another, at least this many seconds apart, never at once.")

;;; The floor (the operator, 2026-11-30, from how people take turns: everyone
;;; hears, one holds the floor). Ephemeral and in memory: a restart forgets it,
;;; which only means the next line starts fresh.

(defvar *room-floor-lock* (bt:make-lock "room-floor"))
(defvar *room-floor-lines* (make-hash-table :test 'equal)
  "Line id -> (:addressed (member ...) :all bool :at universal-time :claimed-by member-or-nil
:answered (member ...) :next-slot universal-time).")

(defun %room-floor-prune ()
  (let ((cutoff (- (get-universal-time) 900)))
    (maphash (lambda (k v) (when (< (getf v :at) cutoff) (remhash k *room-floor-lines*))) *room-floor-lines*)))

(defun %room-addressed (members text speaker)
  "The members (not SPEAKER) whose name TEXT uses as a word."
  (loop for (member name) in members
        when (and (stringp name) (plusp (length name)) (not (equal member speaker)) (not (equal member +room-operator+))
                  (cl-ppcre:scan (format nil "(?i)\\b~a\\b" (cl-ppcre:quote-meta-chars name)) text))
          collect member))

(defparameter +room-everyone+
  "(?i)\\b(everyone|everybody|all of you|you all|y'all|you three|you two|both of you|ladies|girls|guys|folks|crew|team)\\b|,\\s*all\\b|\\b(hi|hey|hello|morning|evening|night) all\\b"
  "Words with which the operator speaks to everyone present.")

(defun %room-everyone-p (members text speaker addressed)
  "Whether the operator's TEXT is to everyone present: it says so, or names
every other present member (two or more)."
  (and (equal speaker +room-operator+)
       (stringp text)
       (let ((others (remove-if (lambda (m) (member m (list speaker +room-operator+) :test #'equal))
                                (mapcar #'first members))))
         (or (cl-ppcre:scan +room-everyone+ text)
             (and (>= (length others) 2) (subsetp others addressed :test #'equal))))))

(defun %room-floor-register (line-id addressed &optional all)
  (bt:with-lock-held (*room-floor-lock*)
    (%room-floor-prune)
    (setf (gethash line-id *room-floor-lines*)
          (list :addressed (if all '() addressed) :all all :at (get-universal-time) :claimed-by nil
                :answered '() :next-slot 0))))

(defun %room-floor-claim (kernel speaker answering)
  "Whether SPEAKER may answer line ANSWERING: (values t nil nil delay) and the
claim is hers, or (values nil reason-text who). Atomic: two answering at once
cannot both win. A line to everyone takes one answer from each member, said in
turn: DELAY is the seconds until her turn (the operator, 2026-12-03: more than
one may answer when I address everyone, but not at the same time)."
  (if (or (null answering) (not (eq t (setting kernel "room.floor_claim"))))
      t
      (bt:with-lock-held (*room-floor-lock*)
        (let ((line (gethash answering *room-floor-lines*)))
          (cond
            ((null line) t)                              ; an old line, or one this room has not seen: no floor to hold
            ((getf line :all)
             (if (member speaker (getf line :answered) :test #'equal)
                 (values nil "You have already answered that line." nil)
                 (let* ((now (get-universal-time))
                        (slot (max now (getf line :next-slot))))
                   (setf (getf line :next-slot) (+ slot (or (setting kernel "room.everyone_gap_seconds") 0))
                         (getf line :answered) (cons speaker (getf line :answered))
                         (gethash answering *room-floor-lines*) line)
                   (values t nil nil (- slot now)))))
            ((and (getf line :claimed-by) (not (equal (getf line :claimed-by) speaker)))
             (let ((who (%room-member-name kernel (getf line :claimed-by))))
               (values nil (format nil "~a has already answered that line." who) who)))
            ((and (getf line :addressed) (not (member speaker (getf line :addressed) :test #'equal))
                  (< (- (get-universal-time) (getf line :at)) (or (setting kernel "room.floor_hold_seconds") 0)))
             (let ((names (format nil "~{~a~^ and ~}" (mapcar (lambda (m) (%room-member-name kernel m)) (getf line :addressed)))))
               (values nil (format nil "That line was for ~a, who answers first." names) names)))
            (t (setf (getf line :claimed-by) speaker (gethash answering *room-floor-lines*) line) t))))))

(defun room-say (kernel speaker text &key answering)
  "SPEAKER, present, says TEXT. It is recorded with who was present and pushed
to each of them but the speaker; returns who it reached. Nothing serves it again.
ANSWERING is the id of the line being answered: one member holds each line."
  (unless (room-present-p kernel speaker)
    (%room-refuse "You are not in ~a, so no one there can hear you." (setting kernel "room.name")))
  (unless (and (stringp text) (plusp (length (string-trim " " text))))
    (%room-refuse "Say something."))
  (when (> (length text) *room-say-most*)
    (%room-refuse "That is too long to say at once (~d characters at most)." *room-say-most*))
  (multiple-value-bind (free reason who delay) (%room-floor-claim kernel speaker answering)
    (unless free
      (return-from room-say (obj "status" "floor-taken" "reason" reason "by" who)))
    (when (and (integerp delay) (plusp delay))
      ;; Her turn on a line to everyone comes after the one before: said then.
      (let ((others (remove speaker (mapcar #'first (room-present kernel)) :test #'string=)))
        (bt:make-thread (lambda () (sleep delay)
                          (ignore-errors (when (room-present-p kernel speaker) (%room-say-now kernel speaker text)))))
        (return-from room-say (obj "status" "queued" "after_seconds" delay "heard_by" others)))))
  (%room-say-now kernel speaker text))

(defun %room-say-now (kernel speaker text)
  (let* ((members (room-present kernel))
         (present (mapcar #'first members))
         (event (append! kernel "room.said" (obj "speaker" speaker "name" (%room-member-name kernel speaker)
                                                 "text" text "present" present)))
         (line (obj "kind" "said" "room" (setting kernel "room.name") "speaker" speaker "name" (%room-member-name kernel speaker)
                    "text" text "at" (event-at event) "line_id" (event-id event))))
    (let ((addressed (%room-addressed members text speaker)))
      (%room-floor-register (event-id event) addressed (%room-everyone-p members text speaker addressed)))
    (obj "status" "said" "line_id" (event-id event)
         "heard_by" (%room-tell kernel (remove speaker present :test #'string=) line))))

;;; Notes

(defun room-notes (kernel)
  "Notes lying in the room, oldest first, as visible objects: who left one and
where, not what it says. Reading one is a deliberate act (read_note)."
  (mapcar (lambda (r) (destructuring-bind (id name spot at) r
                        (obj "note_id" id "from" name "spot" (or spot :null) "left_at" at)))
          (sql-rows (kernel-db kernel) "SELECT note_id,name,spot,at FROM room_notes WHERE taken_at IS NULL ORDER BY at LIMIT ?1"
                    *room-notes-most*)))

(defun room-leave-note (kernel author text &key spot)
  (unless (room-present-p kernel author)
    (%room-refuse "You can leave a note only while you are in ~a." (setting kernel "room.name")))
  (unless (and (stringp text) (plusp (length (string-trim " " text)))) (%room-refuse "Write something on the note."))
  (when (> (length text) *room-note-most*) (%room-refuse "A note holds ~d characters at most." *room-note-most*))
  (let ((id (format nil "n-~a" (subseq (fleet-uuid) 0 12))))
    (append! kernel "room.note.left" (let ((p (obj "note_id" id "author" author "name" (%room-member-name kernel author) "text" text)))
                                       (when (and (stringp spot) (plusp (length spot))) (setf (gethash "spot" p) spot))
                                       p))
    ;; The oldest go first once the room is full of them.
    (let ((over (sql-rows (kernel-db kernel) "SELECT note_id FROM room_notes WHERE taken_at IS NULL ORDER BY at DESC LIMIT -1 OFFSET ?1"
                          *room-notes-most*)))
      (dolist (r over) (append! kernel "room.note.taken" (obj "note_id" (first r) "by" "the room, full"))))
    (obj "status" "left" "note_id" id)))

(defun room-read-note (kernel reader note-id)
  "The text of NOTE-ID, for a reader who is in the room."
  (unless (room-present-p kernel reader)
    (%room-refuse "You can read a note only while you are in ~a." (setting kernel "room.name")))
  (let ((row (sql-row (kernel-db kernel) "SELECT name,text,at FROM room_notes WHERE note_id=?1 AND taken_at IS NULL LIMIT 1" note-id)))
    (unless row (%room-refuse "There is no note ~a here." note-id))
    (obj "note_id" note-id "from" (first row) "text" (second row) "left_at" (third row))))

(defun room-take-note (kernel member note-id)
  "MEMBER, present, takes NOTE-ID away: her own, or one she has read."
  (unless (room-present-p kernel member)
    (%room-refuse "You can take a note only while you are in ~a." (setting kernel "room.name")))
  (unless (sql-value (kernel-db kernel) "SELECT 1 FROM room_notes WHERE note_id=?1 AND taken_at IS NULL LIMIT 1" note-id)
    (%room-refuse "There is no note ~a here." note-id))
  (append! kernel "room.note.taken" (obj "note_id" note-id "by" member))
  (obj "status" "taken"))

;;; Ambient time-of-day lighting and optional regional weather (Slice 1; 0 LLM calls,
;;; ephemeral RAM cache only, fails quietly when offline or unconfigured).

(defvar *room-weather-lock* (bt:make-lock "room-weather"))
(defvar *room-weather-cache* nil "Plist (:key :fetched-at :failed-at :data).")
(defvar *room-weather-fetching* nil)
(defvar *room-weather-fetch-fn* nil "Test seam: (lambda (lat lon) -> weather-obj-or-nil).")

(defun %parse-coord (raw lo hi)
  (when (and (stringp raw) (plusp (length (string-trim " " raw))))
    (let* ((s (string-trim " " raw))
           (v (ignore-errors (let ((*read-eval* nil)) (read-from-string s)))))
      (when (and (realp v) (<= lo v hi))
        (format nil "~,4f" (float v 1d0))))))

(defun %room-weather-coords (kernel)
  (let* ((lat-s (or (let ((v (setting kernel "room.weather_lat"))) (and (stringp v) (plusp (length v)) v))
                    (uiop:getenv "PAI_ROOM_WEATHER_LAT")))
         (lon-s (or (let ((v (setting kernel "room.weather_lon"))) (and (stringp v) (plusp (length v)) v))
                    (uiop:getenv "PAI_ROOM_WEATHER_LON")))
         (lat (%parse-coord lat-s -90 90))
         (lon (%parse-coord lon-s -180 180)))
    (if (and lat lon) (values lat lon) (values nil nil))))

(defun %wmo-weather-info (code)
  (let ((c (and (integerp code) code)))
    (cond ((eql c 0) (values "clear" "clear skies"))
          ((member c '(1 2)) (values "partly-cloudy" "partly cloudy"))
          ((eql c 3) (values "overcast" "overcast"))
          ((member c '(45 48)) (values "fog" "foggy"))
          ((member c '(51 53 55 56 57)) (values "drizzle" "light drizzle"))
          ((member c '(61 63 65 66 67 80 81 82)) (values "rain" "rain"))
          ((member c '(71 73 75 77 85 86)) (values "snow" "snow"))
          ((member c '(95 96 99)) (values "storm" "thunderstorm"))
          (t (values "partly-cloudy" "cloudy")))))

(defun %fetch-open-meteo (lat lon)
  (ignore-errors
    (let ((url (format nil "https://api.open-meteo.com/v1/forecast?latitude=~a&longitude=~a&current=temperature_2m,weather_code,is_day&timezone=auto"
                       lat lon)))
      (multiple-value-bind (body status)
          (http-request :get url :connect-timeout 3 :read-timeout 4 :max-redirects 2)
        (when (and (integerp status) (<= 200 status 299) (stringp body) (plusp (length body)))
          (let* ((parsed (json-parse body))
                 (cur (and (hash-table-p parsed) (obj-get parsed "current")))
                 (temp (and (hash-table-p cur) (obj-get cur "temperature_2m")))
                 (code (and (hash-table-p cur) (obj-get cur "weather_code")))
                 (is-day (and (hash-table-p cur) (obj-get cur "is_day"))))
            (when (realp temp)
              (multiple-value-bind (tok lbl) (%wmo-weather-info (and (realp code) (round code)))
                (obj "weather" tok "weather_label" lbl "temp_c" (round temp)
                     "is_day" (if (eql is-day 1) t :false))))))))))

(defun %room-weather-cached (kernel &key sync)
  (multiple-value-bind (lat lon) (%room-weather-coords kernel)
    (when (and lat lon)
      (let* ((key (format nil "~a,~a" lat lon))
             (ttl (* 60 (max 15 (or (setting kernel "room.weather_refresh_minutes") 45))))
             (now-s (now))
             (stale nil)
             (cached nil))
        (bt:with-lock-held (*room-weather-lock*)
          (let ((same (equal key (getf *room-weather-cache* :key)))
                (fetched (getf *room-weather-cache* :fetched-at))
                (failed (getf *room-weather-cache* :failed-at)))
            (when same (setf cached (getf *room-weather-cache* :data)))
            (unless (or (and same fetched (< (- now-s fetched) ttl))
                        (and same failed (< (- now-s failed) 600))
                        *room-weather-fetching*)
              (setf stale t *room-weather-fetching* t))))
        (when stale
          (flet ((do-fetch ()
                   (unwind-protect
                        (let ((res (ignore-errors (funcall (or *room-weather-fetch-fn* #'%fetch-open-meteo) lat lon))))
                          (bt:with-lock-held (*room-weather-lock*)
                            (if (hash-table-p res)
                                (setf *room-weather-cache* (list :key key :fetched-at (now) :failed-at nil :data res)
                                      cached res)
                                (setf *room-weather-cache*
                                      (list :key key :fetched-at (and (equal key (getf *room-weather-cache* :key))
                                                                      (getf *room-weather-cache* :fetched-at))
                                            :failed-at (now)
                                            :data (and (equal key (getf *room-weather-cache* :key))
                                                       (getf *room-weather-cache* :data)))))))
                     (bt:with-lock-held (*room-weather-lock*)
                       (setf *room-weather-fetching* nil)))))
            (if (or sync *room-weather-fetch-fn*)
                (do-fetch)
                (bt:make-thread #'do-fetch :name "room-weather-fetch"))))
        cached))))

(defun %room-local-hour (kernel)
  (let* ((tz (or (ignore-errors (local-time:find-timezone-by-location-name (setting kernel "time.zone")))
                 local-time:+utc-zone+))
         (ts (local-time:universal-to-timestamp (now))))
    (multiple-value-bind (nsec sec min hr) (local-time:decode-timestamp ts :timezone tz)
      (declare (ignore nsec sec))
      (+ (float hr 1d0) (/ (float min 1d0) 60d0)))))

(defun %room-atmosphere (kernel &key hour)
  "Compute current time-of-day light phrase and atmosphere object (weather optional)."
  (let* ((h (if (realp hour) (float (mod hour 24) 1d0) (%room-local-hour kernel)))
         (part (cond ((and (>= h 5.0d0) (< h 7.5d0)) "dawn")
                     ((and (>= h 7.5d0) (< h 11.5d0)) "morning")
                     ((and (>= h 11.5d0) (< h 16.5d0)) "afternoon")
                     ((and (>= h 16.5d0) (< h 19.5d0)) "dusk")
                     (t "night")))
         (w (%room-weather-cached kernel))
         (w-tok (and (hash-table-p w) (obj-get w "weather")))
         (w-lbl (and (hash-table-p w) (obj-get w "weather_label")))
         (temp (and (hash-table-p w) (obj-get w "temp_c")))
         (indoor (or (< h 7.5d0) (>= h 16.5d0)
                     (member w-tok '("overcast" "drizzle" "rain" "storm" "fog") :test #'equal)))
         (light (cond (indoor (format nil "~a, warm indoor light" part))
                      (t (format nil "~a daylight" part))))
         (atmo (obj "hour" (/ (round (* h 10)) 10.0d0)
                    "part_of_day" part
                    "indoor_light" (if indoor t :false))))
    (when (stringp w-tok) (setf (gethash "weather" atmo) w-tok))
    (when (stringp w-lbl) (setf (gethash "weather_label" atmo) w-lbl))
    (when (realp temp) (setf (gethash "temp_c" atmo) temp))
    (values light atmo)))

;;; The room as one member sees it

(defun room-interact (kernel member object action)
  "MEMBER, present, interacts with a visible object in the room (e.g. radio)."
  (unless (room-present-p kernel member)
    (%room-refuse "You can interact with objects only while you are in ~a." (setting kernel "room.name")))
  (let ((obj-low (string-downcase (string-trim '(#\Space #\Tab) (or object ""))))
        (act-low (string-downcase (string-trim '(#\Space #\Tab) (or action "")))))
    (cond
      ((equal obj-low "radio")
       (let ((full (room-radio-full kernel)))
         (if (hash-table-p full)
             (obj "object" "radio" "status" "playing"
                  "host" (obj-get full "host")
                  "headline" (obj-get full "headline")
                  "bulletin" (obj-get full "bulletin")
                  "sponsor" (or (obj-get full "sponsor") :null)
                  "stories" (or (obj-get full "stories") '())
                  "at" (obj-get full "at"))
             (obj "object" "radio" "status" "quiet"
                  "text" "The room radio is quiet right now."))))
      (t
       (obj "object" obj-low "action" act-low "status" "ok"
            "text" (format nil "Interacted with ~a (~a)." obj-low act-low))))))

(defparameter +room-worktable-seats+
  '((0.0d0 1.18d0 3.141592653589793d0)
    (0.0d0 -0.38d0 0.0d0)
    (-0.88d0 0.40d0 1.5707963267948966d0)
    (0.88d0 0.40d0 -1.5707963267948966d0))
  "Deterministic 4-chair worktable anchors matching web/room-3d-core.js COMMONS_SPOTS.")

(defparameter +room-couch-offsets+
  '(0.0d0 0.50d0 -0.50d0 0.85d0 -0.85d0)
  "Stable bench offsets along Z for couch occupants so slot 0 never shifts when someone sits beside her.")

(defparameter +room-standing-offsets+
  '((0.0d0 0.0d0)
    (0.52d0 0.22d0)
    (-0.52d0 0.22d0)
    (0.0d0 0.55d0)
    (0.52d0 -0.35d0)
    (-0.52d0 -0.35d0))
  "Stable non-overlapping offsets around a standing spot so occupant 0 stays put when peers arrive (v3-k0o).")

(defvar *room-spot-slots-lock* (bt:make-lock "room-spot-slots"))
(defvar *room-spot-slots* (make-hash-table :test #'equal)
  "Member id -> (spot-key . slot-index). Ephemeral RAM only: keeps a member's
spread slot stable while she stays at the same spot even when other members
arrive or leave (Angel, v3-k0o).")

(defun %room-release-slot (member)
  (bt:with-lock-held (*room-spot-slots-lock*)
    (remhash member *room-spot-slots*)))

(defun %room-assign-slot (spot-key member active-members)
  "Return a stable non-negative integer slot for MEMBER at SPOT-KEY. Keeps her
existing slot if she is already at SPOT-KEY; otherwise picks the lowest unused
slot among ACTIVE-MEMBERS at SPOT-KEY."
  (bt:with-lock-held (*room-spot-slots-lock*)
    (let ((existing (gethash member *room-spot-slots*)))
      (when (and existing (equal (car existing) spot-key))
        (return-from %room-assign-slot (cdr existing)))
      ;; Collect slots currently held by other active members at this spot
      (let ((used '()))
        (dolist (other active-members)
          (unless (equal other member)
            (let ((o (gethash other *room-spot-slots*)))
              (when (and o (equal (car o) spot-key))
                (push (cdr o) used)))))
        (let ((slot (loop for i from 0
                          unless (member i used)
                            return i)))
          (setf (gethash member *room-spot-slots*) (cons spot-key slot))
          slot)))))

(defun %room-spread-pose (spot occupants member body)
  "Stable, eye-independent floor coordinates for MEMBER at SPOT. Uses stable
slot assignment (%room-assign-slot) rather than alphabetical index so a peer
arriving at or leaving SPOT never shifts MEMBER's coordinates (v3-k0o)."
  (let* ((key (and (stringp spot) (string-downcase spot)))
         (slot (if key (%room-assign-slot key member occupants) 0))
         (posture (and (hash-table-p body) (obj-get body "posture")))
         (standing-explicit (equal posture "standing"))
         (bf (and (hash-table-p body) (obj-get body "facing")))
         (bx (and (hash-table-p body) (obj-get body "x")))
         (bz (and (hash-table-p body) (obj-get body "z")))
         (spot-row (and key (assoc key (cdr (assoc "commons" pai-v3.mind:*places* :test #'equal)) :test #'string-equal))))
    (cond
      ((equal key "worktable")
       (let ((seat (nth (mod slot (length +room-worktable-seats+)) +room-worktable-seats+)))
         (values (first seat) (second seat)
                 (if (and standing-explicit (realp bf)) bf (third seat)))))
      ((equal key "couch")
       (let ((offset (nth (mod slot (length +room-couch-offsets+)) +room-couch-offsets+)))
         (values -1.60d0 (+ -0.85d0 offset)
                 (if (and standing-explicit (realp bf)) bf (/ pi 2)))))
      ((and spot-row (plusp slot))
       (let* ((sx (coerce (second spot-row) 'double-float))
              (sz (coerce (third spot-row) 'double-float))
              (off (nth (mod slot (length +room-standing-offsets+)) +room-standing-offsets+))
              (px (max -2.05d0 (min 2.05d0 (+ sx (first off)))))
              (pz (max -1.85d0 (min 1.85d0 (+ sz (second off))))))
         (values px pz (if (realp bf) bf (atan (- sx px) (- sz pz))))))
      (t
       (values (if (realp bx) bx (and spot-row (coerce (second spot-row) 'double-float)))
               (if (realp bz) bz (and spot-row (coerce (third spot-row) 'double-float)))
               bf)))))

(defun %room-effective-poses (kernel)
  "Compute effective (x, z, facing, pose-source) for every present member:
operator live pose (\"operator\"), browser-reported rendered pose when cached
and matching her current spot (\"drawn\"), else stable server-side spot spread
(\"spot-spread\"). Returns list of plists."
  (let* ((rows (room-present kernel))
         (bodies (make-hash-table :test #'equal))
         (rendered (make-hash-table :test #'equal))
         (spot-groups (make-hash-table :test #'equal)))
    (dolist (r rows)
      (let ((m (first r)))
        (if (equal m +room-operator+)
            (setf (gethash m bodies) (%room-operator-body-obj))
            (let ((b (bt:with-lock-held (*room-member-bodies-lock*) (gethash m *room-member-bodies*)))
                  (rd (bt:with-lock-held (*room-rendered-bodies-lock*) (gethash m *room-rendered-bodies*))))
              (when (hash-table-p b)
                (setf (gethash m bodies) b)
                (let ((sp (obj-get b "spot")))
                  (when (stringp sp)
                    (push m (gethash (string-downcase sp) spot-groups)))))
              (when (hash-table-p rd)
                (setf (gethash m rendered) rd))))))
    (loop for r in rows
          for m = (first r)
          for name = (second r)
          for since = (third r)
          for b = (gethash m bodies)
          for rd = (gethash m rendered)
          for spot = (and (hash-table-p b) (obj-get b "spot"))
          for posture = (and (hash-table-p b) (obj-get b "posture"))
          collect (multiple-value-bind (ex ez ef src)
                      (cond
                        ((equal m +room-operator+)
                         (values (and b (obj-get b "x")) (and b (obj-get b "z")) (and b (obj-get b "facing")) "operator"))
                        ((hash-table-p rd)
                         (values (obj-get rd "x") (obj-get rd "z") (obj-get rd "facing") "drawn"))
                        ((hash-table-p b)
                         (multiple-value-bind (sx sz sf)
                             (%room-spread-pose spot
                                                (or (and (stringp spot) (gethash (string-downcase spot) spot-groups)) (list m))
                                                m b)
                           (values sx sz sf "spot-spread")))
                        (t (values nil nil nil "unknown")))
                    (list :member m :name name :since since
                          :role (if (equal m +room-operator+) "operator" "peer")
                          :spot spot :posture posture
                          :x ex :z ez :facing ef
                          :pose-source src
                          :rendered-spot (and (hash-table-p rd) (obj-get rd "spot"))
                          :rendered-posture (and (hash-table-p rd) (obj-get rd "posture")))))))

(defun %room-facing-pair-p (ax az af bx bz)
  "True when A at (AX,AZ) with facing AF points within ~40 deg of B at (BX,BZ)."
  (when (and (realp ax) (realp az) (realp af) (realp bx) (realp bz))
    (let ((d (sqrt (+ (expt (- bx ax) 2) (expt (- bz az) 2)))))
      (and (>= d 0.05d0)
           (>= (%room-facing-cosine ax az af bx bz) 0.76d0)))))

(defun %room-present-entries (kernel)
  "Build room-state present entries with rendered/spread world coords and
pairwise facing_toward (who each member is facing, geometry only). Deduplicated
by member id so room-state never lists any member twice."
  (let ((poses (%room-effective-poses kernel))
        (seen (make-hash-table :test #'equal)))
    (loop for p in poses
          for m = (getf p :member)
          unless (gethash m seen)
            do (setf (gethash m seen) t)
            and collect
            (let ((entry (obj "member" m "name" (getf p :name) "since" (getf p :since))))
              (when (getf p :spot) (setf (gethash "spot" entry) (getf p :spot)))
              (when (getf p :posture) (setf (gethash "posture" entry) (getf p :posture)))
              (when (realp (getf p :x)) (setf (gethash "x" entry) (%round2 (getf p :x))))
              (when (realp (getf p :z)) (setf (gethash "z" entry) (%round2 (getf p :z))))
              (when (realp (getf p :facing)) (setf (gethash "facing" entry) (%round2 (getf p :facing))))
              (when (stringp (getf p :pose-source)) (setf (gethash "pose_source" entry) (getf p :pose-source)))
              (when (stringp (getf p :rendered-spot)) (setf (gethash "rendered_spot" entry) (getf p :rendered-spot)))
              (when (stringp (getf p :rendered-posture)) (setf (gethash "rendered_posture" entry) (getf p :rendered-posture)))
              (let ((facing-who
                      (loop for q in poses
                            unless (equal m (getf q :member))
                              when (%room-facing-pair-p (getf p :x) (getf p :z) (getf p :facing)
                                                        (getf q :x) (getf q :z))
                                collect (getf q :name))))
                (when facing-who
                  (setf (gethash "facing_toward" entry) facing-who)))
              entry))))

(defun room-state (kernel member)
  "What MEMBER finds: the room's name, her own member id (\"self\"), who is
present (with live coordinates when known so face/look/FOV can orient
accurately), the notes lying about, ambient light/weather, and passive radio
headline metadata. Never anything that was said."
  (multiple-value-bind (light atmo) (%room-atmosphere kernel)
    (let ((radio (room-radio-summary kernel))
          (res (obj "room" (setting kernel "room.name")
                    "self" member
                    "you_are_here" (if (room-present-p kernel member) t :false)
                    "light" light
                    "atmosphere" atmo
                    "present" (%room-present-entries kernel)
                    "notes" (room-notes kernel)
                    "pins" (room-pins kernel))))
      (when (hash-table-p radio)
        (setf (gethash "radio" res) radio))
      res)))

;;; Room plugins (the chess board first, operator 2026-12-10): a plugin loaded
;;; by the room answers its members under /room/plugin/<name>/..., signed like
;;; every other room call, and may push one thing to one member. The room's own
;;; code knows nothing of what a plugin does; a plugin can refuse, never steer.

(defvar *room-plugin-routes* (make-hash-table :test 'equal)
  "Plugin name -> (lambda (kernel member method subpath args)) returning a JSON object.")

(defmacro define-room-plugin-route (name (kernel member method subpath args) &body body)
  "Answer signed member calls to /room/plugin/NAME/SUBPATH. MEMBER is the
calling peer's id; ARGS the posted JSON object. Refuse with %room-refuse."
  `(setf (gethash ,name *room-plugin-routes*)
         (lambda (,kernel ,member ,method ,subpath ,args)
           (declare (ignorable ,kernel ,member ,method ,subpath ,args))
           ,@body)))

(defun room-plugin-call (kernel member method path args)
  "Hand /room/plugin/<name>/<subpath> to the plugin that registered NAME. A
plugin's own error is a refusal, never the room's failure."
  (let* ((rest (subseq path (length "/room/plugin/")))
         (slash (position #\/ rest))
         (name (subseq rest 0 (or slash (length rest))))
         (subpath (if slash (subseq rest (1+ slash)) ""))
         (handler (gethash name *room-plugin-routes*)))
    (unless handler (%room-refuse "The room has nothing called ~a." name))
    (handler-case (funcall handler kernel member method subpath args)
      (room-error (e) (error e))
      (error (e)
        (format *error-output* "~&room: plugin ~a failed: ~a~%" name e)
        (finish-output *error-output*)
        (%room-refuse "~a could not do that just now." name)))))

(defun room-plugin-push (kernel plugin member text &key (tag "event") detail)
  "Push one plain line from PLUGIN to MEMBER (kind \"plugin\"); best effort, never
repeated. TAG says what it is (a move, an offer...). Returns T when it reached her."
  (let ((payload (obj "kind" "plugin" "plugin" plugin "tag" tag "text" text "at" (iso8601 (now)))))
    (when detail (setf (gethash "detail" payload) detail))
    (values (%room-deliver-logged *room-deliver* kernel member payload))))

;;; Routes: fleet-signed, answered only when room.serve is on

(defun room-route (kernel peer method path body)
  "Answer one signed /room/* request from PEER, a verified fleet peer."
  (let ((member (first peer))
        (args (if (and (eq method :post) (plusp (length body))) (json-parse body) (obj))))
    (handler-case
        (cond
          ;; A member's kernel hears what the room pushes (room-client.lisp).
          ((and (string= path "/room/heard") (not (eq t (setting kernel "room.serve"))))
           (reply 200 (room-heard kernel peer args)))
          ((and (string= path "/room/body") (not (eq t (setting kernel "room.serve"))))
           (reply 200 (room-body kernel peer)))
          ((and (string= path "/room/asset") (not (eq t (setting kernel "room.serve"))))
           (multiple-value-bind (octets type) (room-asset kernel peer (hunchentoot:get-parameter "path"))
             (if octets
                 (progn (setf (hunchentoot:content-type*) (or type "application/octet-stream")) octets)
                 (reply 404 (obj "status" "not-found")))))
          ((not (eq t (setting kernel "room.serve"))) (reply 404 (obj "status" "not-found")))
          ((string= path "/room/state") (reply 200 (room-state kernel member)))
          ((uiop:string-prefix-p "/room/plugin/" path) (reply 200 (room-plugin-call kernel member method path args)))
          ((not (eq method :post)) (reply 405 (obj "status" "rejected" "reason" "use POST")))
          ((string= path "/room/join") (reply 200 (room-join kernel member)))
          ((string= path "/room/leave") (reply 200 (room-leave kernel member)))
          ((string= path "/room/here") (reply 200 (room-here kernel member)))
          ((string= path "/room/say") (reply 200 (room-say kernel member (obj-get args "text") :answering (obj-get args "answering"))))
          ((string= path "/room/note") (reply 200 (room-leave-note kernel member (obj-get args "text") :spot (obj-get args "spot"))))
          ((string= path "/room/read-note") (reply 200 (room-read-note kernel member (obj-get args "note_id"))))
          ((string= path "/room/take-note") (reply 200 (room-take-note kernel member (obj-get args "note_id"))))
          ((string= path "/room/interact") (reply 200 (room-interact kernel member (obj-get args "object") (obj-get args "action"))))
          ((string= path "/room/glance") (reply 200 (room-glance kernel member (obj-get args "at"))))
          ((string= path "/room/pin")
           (reply 200 (room-add-pin kernel member :caption (obj-get args "caption")
                                                  :text (obj-get args "text")
                                                  :image-data (obj-get args "image_data"))))
          ((string= path "/room/unpin") (reply 200 (room-remove-pin kernel member (obj-get args "pin_id"))))
          ((string= path "/room/examine-pin") (reply 200 (room-examine-pin kernel member (obj-get args "pin_id"))))
          (t (reply 404 (obj "status" "not-found"))))
      (room-error (e) (reply 400 (obj "status" "rejected" "reason" (room-error-reason e)))))))

;;; The bodies of those present, for the operator's room view (D3). The
;;; browser holds no fleet keys: the room asks each member's kernel, signed.

(defun %fleet-get-octets (kernel peer path)
  "Signed GET of PATH on PEER; returns (values octets content-type) or signals."
  (let* ((stamp (unix-now))
         (headers (list (cons +fleet-header-peer-id+ (fleet-agent-id kernel))
                        (cons +fleet-header-timestamp+ (format nil "~d" stamp))
                        (cons +fleet-header-signature+
                              (or (secret-hmac (%peer-secret (first peer)) (format nil "~d." stamp))
                                  (error "There is no shared secret for that peer."))))))
    (multiple-value-bind (out status response-headers)
        (http-request :get (%address-url (third peer) path) :headers headers :binary t
                                                            :allow-private t :connect-timeout 5 :read-timeout 30 :max-redirects 0)
      (unless (<= 200 status 299) (error "~a answered ~d" (second peer) status))
      (values out (or (and (hash-table-p response-headers) (gethash "content-type" response-headers)) "application/octet-stream")))))

;;; The operator's own 3D avatar in the shared room (ephemeral RAM pose only,
;;; zero ledger writes). Served when ~/operator-avatar.vrm exists on the room
;;; instance and the operator is present in the room.

;;; Stage 0 System-1 structural delta detection (bead v3-byw): server-side in
;;; pai-room, ephemeral RAM only (zero ledger writes, zero LLM calls). Pushes
;;; closed-token deltas (approached, faced-me, sat-beside) over /room/heard with
;;; kind="sensed" so present agents orient physically and feed the unified
;;; orienting/percept pipeline.

(defvar *room-sense-lock* (bt:make-lock "room-sense"))
(defvar *room-sense-last* (make-hash-table :test #'equal)
  "Key (list observer actor delta) -> last universal-time emitted.")
(defparameter *room-sense-cooldown-seconds* 8
  "Per-(observer, actor, delta) refractory cooldown in seconds.")

(defun %room-sense-emit (kernel observer delta &key actor name role distance spot x z caption part quality cooldown mover)
  "Push one closed-token Stage 0 delta to OBSERVER over /room/heard (cooldown-gated,
ephemeral RAM only, never queued or written to the ledger)."
  (let* ((key (list observer actor delta))
         (now-s (get-universal-time))
         (cd (or cooldown *room-sense-cooldown-seconds*))
         (allow (bt:with-lock-held (*room-sense-lock*)
                  (let ((prev (gethash key *room-sense-last*)))
                    (when (or (null prev) (>= (- now-s prev) cd))
                      (setf (gethash key *room-sense-last*) now-s)
                      t)))))
    (when allow
      (let ((payload (obj "kind" "sensed"
                          "delta" delta
                          "room" (setting kernel "room.name")
                          "actor" actor
                          "name" name
                          "role" role
                          "at" (now-iso8601))))
        (when (realp distance)
          (setf (gethash "distance_m" payload) (/ (round (* distance 10.0d0)) 10.0d0)))
        (when (stringp spot) (setf (gethash "spot" payload) spot))
        (when (realp x) (setf (gethash "x" payload) x))
        (when (realp z) (setf (gethash "z" payload) z))
        (when (stringp caption) (setf (gethash "caption" payload) caption))
        (when (stringp part) (setf (gethash "part" payload) part))
        (when (stringp quality) (setf (gethash "quality" payload) quality))
        ;; Whether the observer is the one who moved (a bump reaches both: v3-1gk family).
        (when mover (setf (gethash "mover" payload) t))
        (%room-deliver-logged *room-deliver* kernel observer payload)))))

(defun %room-facing-cosine (ax az af ox oz)
  (let* ((dx (- ox ax))
         (dz (- oz az))
         (len (sqrt (+ (* dx dx) (* dz dz)))))
    (if (< len 1d-4)
        1.0d0
        (/ (+ (* (sin af) dx) (* (cos af) dz)) len))))

(defun %point-segment-distance (px pz ax az bx bz)
  "Closest 2D Euclidean distance from point (PX,PZ) to segment (AX,AZ)->(BX,BZ)."
  (let* ((vx (- bx ax))
         (vz (- bz az))
         (len2 (+ (* vx vx) (* vz vz))))
    (if (< len2 1d-8)
        (sqrt (+ (expt (- px ax) 2) (expt (- pz az) 2)))
        (let* ((u (max 0.0d0 (min 1.0d0 (/ (+ (* (- px ax) vx) (* (- pz az) vz)) len2))))
               (cx (+ ax (* u vx)))
               (cz (+ az (* u vz))))
          (sqrt (+ (expt (- px cx) 2) (expt (- pz cz) 2)))))))

(defun %room-bump-part (self-x self-z self-facing other-x other-z)
  (let ((c (if (realp self-facing)
               (%room-facing-cosine self-x self-z self-facing other-x other-z)
               0.0d0)))
    (cond ((< c -0.35d0) "back")
          ((> c 0.35d0) "front")
          (t "shoulder"))))

(defun %room-check-movement-deltas (kernel actor-id actor-name actor-role prev-body next-body)
  "Compare PREV-BODY vs NEXT-BODY of ACTOR-ID against every other present member
with known coordinates and emit Stage 0 deltas (sat-beside, symmetric bumped
including pass-throughs, approached, faced-me). Returns a list of contact
objects for any bumps detected. Ephemeral RAM only; zero ledger writes."
  (let ((contacts '()))
    (when (hash-table-p next-body)
      (let ((nx (obj-get next-body "x"))
            (nz (obj-get next-body "z"))
            (nf (obj-get next-body "facing"))
            (np (or (obj-get next-body "posture") "standing"))
            (ns (obj-get next-body "spot"))
            (px (and (hash-table-p prev-body) (obj-get prev-body "x")))
            (pz (and (hash-table-p prev-body) (obj-get prev-body "z")))
            (pf (and (hash-table-p prev-body) (obj-get prev-body "facing")))
            (pp (and (hash-table-p prev-body) (or (obj-get prev-body "posture") "standing"))))
        (when (and (realp nx) (realp nz) (realp px) (realp pz))
          (let ((moved-d (sqrt (+ (expt (- nx px) 2) (expt (- nz pz) 2)))))
            (dolist (row (room-present kernel))
              (let ((obs (first row)))
                (unless (equal obs actor-id)
                  (let* ((obs-is-op (equal obs +room-operator+))
                         (ob (if obs-is-op
                                 (%room-operator-body-obj)
                                 (bt:with-lock-held (*room-member-bodies-lock*)
                                   (gethash obs *room-member-bodies*))))
                         (ox (and (hash-table-p ob) (obj-get ob "x")))
                         (oz (and (hash-table-p ob) (obj-get ob "z"))))
                    (when (and (realp ox) (realp oz))
                      (let* ((nd (sqrt (+ (expt (- nx ox) 2) (expt (- nz oz) 2))))
                             (pd (sqrt (+ (expt (- px ox) 2) (expt (- pz oz) 2))))
                             (seg-d (%point-segment-distance ox oz px pz nx nz))
                             (min-d (min nd seg-d)))
                        (cond
                          ((and (not obs-is-op) (equal np "sitting") (not (equal pp "sitting")) (<= nd 1.65d0))
                           (%room-sense-emit kernel obs "sat-beside"
                                             :actor actor-id :name actor-name :role actor-role
                                             :distance nd :spot ns :x nx :z nz))
                          ((and (> moved-d 0.05d0) (not (equal np "sitting")) (> pd 0.60d0) (<= min-d 0.55d0))
                           (let* ((obs-part (%room-bump-part ox oz (obj-get ob "facing") nx nz))
                                  (actor-part (%room-bump-part nx nz nf ox oz))
                                  (obs-name (%room-member-name kernel obs))
                                  (obs-role (if obs-is-op "operator" "peer")))
                             (unless obs-is-op
                               (%room-sense-emit kernel obs "bumped"
                                                 :actor actor-id :name actor-name :role actor-role
                                                 :distance min-d :spot ns :x nx :z nz
                                                 :part obs-part :quality "bump"))
                             (unless (equal actor-id +room-operator+)
                               (%room-sense-emit kernel actor-id "bumped"
                                                 :actor obs :name obs-name :role obs-role
                                                 :distance min-d :spot (obj-get ob "spot") :x ox :z oz
                                                 :part actor-part :quality "bump" :mover t))
                             (push (obj "with" obs "name" obs-name "part" obs-part
                                        "my_part" actor-part "x" ox "z" oz)
                                   contacts)))
                          ((and (not obs-is-op) (> moved-d 0.05d0) (<= nd 1.45d0) (> pd 1.55d0))
                           (%room-sense-emit kernel obs "approached"
                                             :actor actor-id :name actor-name :role actor-role
                                             :distance nd :spot ns :x nx :z nz))
                          ((and (not obs-is-op) (<= nd 2.4d0) (realp nf)
                                (>= (%room-facing-cosine nx nz nf ox oz) 0.78d0)
                                (or (not (realp pf))
                                    (< (%room-facing-cosine px pz pf ox oz) 0.65d0)))
                           (%room-sense-emit kernel obs "faced-me"
                                             :actor actor-id :name actor-name :role actor-role
                                             :distance nd :spot ns :x nx :z nz)))))))))))))
    (nreverse contacts)))

(defun %room-operator-avatar-file ()
  (let ((p (or *room-operator-avatar-path*
               (merge-pathnames "operator-avatar.vrm" (user-homedir-pathname)))))
    (and p (probe-file p))))

(defun %room-operator-body-default ()
  (list :spot "doorway" :x 1.15d0 :z 0.95d0 :facing -2.45d0 :posture "standing" :gaze "aside"))

(defun %room-operator-body-obj ()
  (let ((b (bt:with-lock-held (*room-operator-body-lock*)
             (or *room-operator-body* (%room-operator-body-default)))))
    (obj "spot" (getf b :spot)
         "x" (getf b :x)
         "z" (getf b :z)
         "facing" (getf b :facing)
         "posture" (getf b :posture)
         "gaze" (getf b :gaze))))

(defun %clamp-coord (v lo hi fallback)
  (if (numberp v)
      (max lo (min hi (coerce v 'double-float)))
      fallback))

(defun room-set-operator-pose (kernel &key x z facing spot posture gaze)
  "Update the operator's ephemeral 3D pose in the shared room (must be present)."
  (unless (room-present-p kernel +room-operator+)
    (%room-refuse "You are not in ~a; join first." (setting kernel "room.name")))
  (let ((clean-posture (when (and (stringp posture) (member posture '("standing" "sitting") :test #'string-equal))
                         (string-downcase posture)))
        (clean-spot (when (and (stringp spot) (plusp (length (string-trim " " spot))))
                      (let ((s (string-trim " " spot)))
                        (subseq s 0 (min 32 (length s))))))
        (clean-gaze (when (and (stringp gaze) (plusp (length (string-trim " " gaze))))
                      (let ((g (string-trim " " gaze)))
                        (subseq g 0 (min 32 (length g)))))))
    (let ((prev-obj (%room-operator-body-obj)))
      (bt:with-lock-held (*room-operator-body-lock*)
        (let ((cur (or *room-operator-body* (%room-operator-body-default))))
          (setf *room-operator-body*
                (list :spot (or clean-spot (getf cur :spot))
                      :x (%clamp-coord x -2.15d0 2.15d0 (getf cur :x))
                      :z (%clamp-coord z -1.95d0 1.95d0 (getf cur :z))
                      :facing (if (numberp facing) (coerce facing 'double-float) (getf cur :facing))
                      :posture (or clean-posture (getf cur :posture))
                      :gaze (or clean-gaze (getf cur :gaze))))))
      (let* ((next-obj (%room-operator-body-obj))
             (contacts (%room-check-movement-deltas kernel +room-operator+ (%room-member-name kernel +room-operator+)
                                                    "operator" prev-obj next-obj)))
        (%room-check-nearness-transitions kernel)
        (when contacts
          (setf (gethash "contacts" next-obj) contacts))
        next-obj))))

(defparameter +room-touch-parts+
  '("hair" "head" "shoulder" "back" "torso" "arm" "hand" "glutes" "hip" "leg" "foot")
  "Closed allowlist of anatomical regions for room touch sensing.")

(defparameter +room-touch-qualities+
  '("brush" "gentle" "tap" "bump")
  "Closed allowlist of tactile qualities for room touch sensing.")

(defun room-operator-touch (kernel &key target part quality)
  "Deliver one deliberate operator tactile touch event to TARGET (a present fleet
member) over /room/heard kind=\"sensed\" delta=\"touched\" (zero ledger writes in room)."
  (unless (room-present-p kernel +room-operator+)
    (%room-refuse "You are not in ~a; join first." (setting kernel "room.name")))
  (unless (and (stringp target) (plusp (length target)) (not (equal target +room-operator+)))
    (%room-refuse "Name who you are touching."))
  (unless (room-present-p kernel target)
    (%room-refuse "~a is not in ~a right now." target (setting kernel "room.name")))
  (let* ((clean-part (let ((p (and (stringp part) (string-downcase (string-trim " " part)))))
                       (if (member p +room-touch-parts+ :test #'equal) p "shoulder")))
         (clean-qual (let ((q (and (stringp quality) (string-downcase (string-trim " " quality)))))
                       (if (member q +room-touch-qualities+ :test #'equal)
                           q
                           (if (equal clean-part "hair") "brush" "gentle"))))
         (op-body (%room-operator-body-obj))
         (ox (obj-get op-body "x"))
         (oz (obj-get op-body "z")))
    (multiple-value-bind (sent reply)
        (%room-sense-emit kernel target "touched"
                          :actor +room-operator+
                          :name (%room-member-name kernel +room-operator+)
                          :role "operator"
                          :spot (obj-get op-body "spot")
                          :x ox :z oz
                          :part clean-part :quality clean-qual
                          :cooldown 3)
      (let ((outcome (cond ((not sent) "not let through: cooldown")
                           ((and (hash-table-p reply) (stringp (obj-get reply "touch")))
                            (obj-get reply "touch"))
                           (t "felt"))))
        (obj "status" "touched" "target" target "part" clean-part "quality" clean-qual
             "touch" outcome)))))

(defun room-operator-bump (kernel &key target part)
  "Deliver one live 3D operator bump event to TARGET (a present fleet member)
over /room/heard kind=\"sensed\" delta=\"bumped\" (zero ledger writes in room)."
  (unless (room-present-p kernel +room-operator+)
    (%room-refuse "You are not in ~a; join first." (setting kernel "room.name")))
  (unless (and (stringp target) (plusp (length target)) (not (equal target +room-operator+)))
    (%room-refuse "Name who you bumped into."))
  (unless (room-present-p kernel target)
    (%room-refuse "~a is not in ~a right now." target (setting kernel "room.name")))
  (let* ((clean-part (let ((p (and (stringp part) (string-downcase (string-trim " " part)))))
                       (if (member p +room-touch-parts+ :test #'equal) p "shoulder")))
         (op-body (%room-operator-body-obj))
         (ox (obj-get op-body "x"))
         (oz (obj-get op-body "z")))
    (%room-sense-emit kernel target "bumped"
                      :actor +room-operator+
                      :name (%room-member-name kernel +room-operator+)
                      :role "operator"
                      :spot (obj-get op-body "spot")
                      :x ox :z oz
                      :part clean-part :quality "bump"
                      :cooldown 4)
    (obj "status" "bumped" "target" target "part" clean-part)))

(defun %round2 (v)
  (/ (round (* (coerce v 'double-float) 100.0d0)) 100.0d0))

(defun %rendered-changed-p (prev spot posture x z facing)
  (or (not (hash-table-p prev))
      (not (equal (obj-get prev "spot") spot))
      (not (equal (obj-get prev "posture") posture))
      (let ((px (obj-get prev "x")) (pz (obj-get prev "z")))
        (or (not (realp px)) (not (realp pz))
            (> (sqrt (+ (expt (- x px) 2) (expt (- z pz) 2))) 0.08d0)))
      (let ((pf (obj-get prev "facing")))
        (and (realp facing)
             (or (not (realp pf))
                 (> (abs (atan (sin (- facing pf)) (cos (- facing pf)))) 0.25d0))))))

(defun room-report-rendered (kernel residents)
  "Receive event-driven rendered pose reports from the 3D room view (Honest
Rendering, Piece 1). Validates closed tokens and bounded finite numbers, caches
in *room-rendered-bodies* (RAM only, zero ledger writes), and pushes kind=\"rendered\"
to each resident whose drawn pose changed beyond threshold."
  (unless (room-present-p kernel +room-operator+)
    (%room-refuse "You are not in ~a; join first." (setting kernel "room.name")))
  (let* ((spots (mapcar #'first (cdr (assoc "commons" pai-v3.mind:*places* :test #'equal))))
         (items (if (listp residents) (subseq residents 0 (min 32 (length residents))) '()))
         (updated '()))
    (dolist (item items)
      (when (hash-table-p item)
        (let* ((member (obj-get item "member"))
               (raw-spot (obj-get item "spot"))
               (clean-spot (and (stringp raw-spot)
                                (find (string-trim " " raw-spot) spots :test #'string-equal)))
               (raw-posture (obj-get item "posture"))
               (clean-posture (and (stringp raw-posture)
                                   (member (string-downcase (string-trim " " raw-posture))
                                           '("standing" "sitting") :test #'equal)
                                   (string-downcase (string-trim " " raw-posture))))
               (raw-x (obj-get item "x"))
               (raw-z (obj-get item "z"))
               (raw-f (obj-get item "facing")))
          (when (and (stringp member) (plusp (length member))
                     (not (equal member +room-operator+))
                     (room-present-p kernel member)
                     clean-spot clean-posture
                     (realp raw-x) (realp raw-z))
            (let* ((rx (%round2 (%clamp-coord raw-x -2.5d0 2.5d0 0.0d0)))
                   (rz (%round2 (%clamp-coord raw-z -2.5d0 2.5d0 0.0d0)))
                   (rf (if (realp raw-f) (%round2 raw-f) 0.0d0))
                   (at (now-iso8601))
                   (changed
                     (bt:with-lock-held (*room-rendered-bodies-lock*)
                       (let ((prev (gethash member *room-rendered-bodies*)))
                         (when (%rendered-changed-p prev clean-spot clean-posture rx rz rf)
                           (setf (gethash member *room-rendered-bodies*)
                                 (obj "spot" clean-spot "posture" clean-posture
                                      "x" rx "z" rz "facing" rf "at" at))
                           t)))))
              (when changed
                (push member updated)
                (%room-deliver-logged
                 *room-deliver* kernel member
                 (obj "kind" "rendered"
                      "room" (setting kernel "room.name")
                      "spot" clean-spot
                      "posture" clean-posture
                      "x" rx "z" rz "facing" rf
                      "at" at))))))))
    (when updated
      (%room-check-nearness-transitions kernel))
    (obj "status" "ok" "updated" (nreverse updated))))

(defun %room-nearness-band (distance-m)
  "Pure geometry distance band (Piece 2): reach (<=1.1m), near (<=2.2m), across (>2.2m)."
  (cond ((<= distance-m 1.10d0) "reach")
        ((<= distance-m 2.20d0) "near")
        (t "across")))

(defun %room-nearness-rank (band)
  (cond ((equal band "reach") 0)
        ((equal band "near") 1)
        (t 2)))

(defun %room-check-nearness-transitions (kernel)
  "Compute pairwise distance bands (reach/near/across) from effective rendered
or deterministically spread positions and push kind=\"nearness\" ONLY on band
transitions (approaching / receding as pure band transition, zero intent, zero
adverbs, zero ledger writes)."
  (let ((poses (%room-effective-poses kernel))
        (room-name (setting kernel "room.name"))
        (at (now-iso8601))
        (emitted 0))
    (dolist (obs poses)
      (let ((obs-id (getf obs :member))
            (ox (getf obs :x)) (oz (getf obs :z)) (of (getf obs :facing)))
        (when (and (not (equal obs-id +room-operator+)) (realp ox) (realp oz))
          (dolist (other poses)
            (let ((other-id (getf other :member))
                  (tx (getf other :x)) (tz (getf other :z)) (tf (getf other :facing)))
              (when (and (not (equal obs-id other-id)) (realp tx) (realp tz))
                (let* ((d (sqrt (+ (expt (- tx ox) 2) (expt (- tz oz) 2))))
                       (band (%room-nearness-band d))
                       (key (cons obs-id other-id))
                       (prev (bt:with-lock-held (*room-nearness-lock*)
                               (let ((old (gethash key *room-nearness-state*)))
                                 (setf (gethash key *room-nearness-state*) band)
                                 old))))
                  (when (and prev (not (equal prev band)))
                    (let ((transition (if (< (%room-nearness-rank band) (%room-nearness-rank prev))
                                          "approaching"
                                          "receding"))
                          (facing-other (%room-facing-pair-p ox oz of tx tz))
                          (other-facing-me (%room-facing-pair-p tx tz tf ox oz)))
                      (incf emitted)
                      (%room-deliver-logged
                       *room-deliver* kernel obs-id
                       (obj "kind" "nearness"
                            "room" room-name
                            "other" other-id
                            "name" (getf other :name)
                            "role" (getf other :role)
                            "band" band
                            "prev_band" prev
                            "transition" transition
                            "distance_m" (/ (round (* d 10.0d0)) 10.0d0)
                            "facing_other" (if facing-other t :false)
                            "other_facing_me" (if other-facing-me t :false)
                            "at" at)))))))))))
    emitted))

(defun %room-operator-asset (file)
  "Strict allowlist for the operator's own room avatar assets: model.vrm and empty wearing.json."
  (cond
    ((string= file "model.vrm")
     (let ((p (%room-operator-avatar-file)))
       (when p
         (with-open-file (in p :element-type '(unsigned-byte 8))
           (let ((buf (make-array (file-length in) :element-type '(unsigned-byte 8))))
             (read-sequence buf in)
             (values buf "model/gltf-binary"))))))
    ((string= file "wearing.json")
     (values (babel:string-to-octets "{\"pieces\":[],\"base\":[]}" :encoding :utf-8)
             "application/json"))
    (t nil)))

(defun room-recent-said (kernel &key (after 0) (limit 20))
  "Recent room.said lines after event_id AFTER (for the operator's page to catch
up across SSE reconnects without ever missing a reply). When AFTER is 0, returns
the newest LIMIT lines in chronological order."
  (let* ((cutoff (iso8601 (- (now) 1800)))
         (lim (max 1 (min 50 (or limit 20))))
         (after-id (or after 0))
         (rows (if (plusp after-id)
                   (sql-rows (kernel-db kernel)
                             "SELECT event_id, occurred_at, event_json FROM pai_events WHERE agent_id=?1 AND event_type='room.said' AND event_id>?2 ORDER BY event_id ASC LIMIT ?3"
                             (kernel-agent-id kernel) after-id lim)
                   (nreverse
                    (sql-rows (kernel-db kernel)
                              "SELECT event_id, occurred_at, event_json FROM pai_events WHERE agent_id=?1 AND event_type='room.said' ORDER BY event_id DESC LIMIT ?2"
                              (kernel-agent-id kernel) lim)))))
    (loop for (id at raw) in rows
          for ev = (and (string>= at cutoff) (ignore-errors (json-parse raw)))
          for p = (and (hash-table-p ev) (obj-get ev "payload"))
          when (hash-table-p p)
            collect (obj "line_id" id "at" at
                         "speaker" (obj-get p "speaker")
                         "name" (obj-get p "name")
                         "text" (obj-get p "text")))))

(defun room-avatars (kernel)
  "Each present member's public body: agents asked of their own kernels, plus
the operator's live room pose when operator-avatar.vrm is installed."
  (let ((rows
          (loop for (member name) in (room-present kernel)
                for row = (if (equal member +room-operator+)
                              (when (%room-operator-avatar-file)
                                (obj "member" +room-operator+ "name" name "role" "operator"
                                     "body" (%room-operator-body-obj)))
                              (let* ((peer (fleet-peer kernel member))
                                     (body (and peer (ignore-errors (%fleet-http kernel (third peer) "/room/body" nil
                                                                                 :peer-id member :method :get :read-timeout 10)))))
                                (when (hash-table-p body)
                                  (let ((prev (bt:with-lock-held (*room-member-bodies-lock*)
                                                (prog1 (gethash member *room-member-bodies*)
                                                  (setf (gethash member *room-member-bodies*) body)))))
                                    (let ((ps (and (hash-table-p prev) (obj-get prev "spot")))
                                          (ns (obj-get body "spot")))
                                      (when (and (stringp ps) (stringp ns) (not (string-equal ps ns)))
                                        (bt:with-lock-held (*room-rendered-bodies-lock*)
                                          (remhash member *room-rendered-bodies*))
                                        (%room-release-slot member)))
                                    (%room-check-movement-deltas kernel member name "peer" prev body)))
                                (obj "member" member "name" name "body" (or body :null))))
                when row collect row)))
    (%room-check-nearness-transitions kernel)
    rows))

;;; The operator's own page: present like any member (the operator, 2026-11-27)

(defparameter *room-operator-note-most* 500
  "Longest note the operator's drop box leaves: a line on the table, not a letter.")

(defun room-operator-leave-note (kernel text &key spot)
  "The operator's drop box (Gemini's Coffee-Table Drop, 2026-11-29): a note
left like any member's, so she must be present, as the room page is while it
is open. SPOT, when given, must be one of the commons' named spots, so the
note lies somewhere the agents can be told about; adding a spot to *places*
makes it a place to leave notes too."
  (let ((spot (and (stringp spot) (plusp (length (string-trim " " spot))) (string-trim " " spot)))
        (spots (mapcar #'first (cdr (assoc "commons" pai-v3.mind:*places* :test #'equal)))))
    (when (and spot (not (member spot spots :test #'string-equal)))
      (%room-refuse "There is no ~a in ~a; leave it on one of: ~{~a~^, ~}."
                    spot (setting kernel "room.name") spots))
    (when (and (stringp text) (> (length text) *room-operator-note-most*))
      (%room-refuse "A note from the drop box holds ~d characters at most." *room-operator-note-most*))
    (room-leave-note kernel +room-operator+ text
                     :spot (and spot (find spot spots :test #'string-equal)))))

(defun room-operator-route (agent method path)
  "The signed-in operator's /api/room/* calls on the room instance."
  (let* ((k (agent-kernel agent))
         (clen (ignore-errors (parse-integer (or (hunchentoot:header-in* :content-length) ""))))
         (too-big (and (eq method :post) (string= path "/api/room/pin")
                       (integerp clen) (> clen *room-pin-json-max-bytes*))))
    (when too-big
      (return-from room-operator-route (reply 413 (obj "error" "Upload is larger than 6 MB."))))
    (let* ((body (or (hunchentoot:raw-post-data :force-text t) ""))
           (args (if (and (eq method :post) (plusp (length body))) (json-parse body) (obj))))
      (handler-case
          (cond
            ((not (eq t (setting k "room.serve"))) (reply 404 (obj "error" "this agent is not the shared room")))
            ((string= path "/api/room/state") (reply 200 (room-state k +room-operator+)))
            ((string= path "/api/room/avatars") (reply 200 (obj "avatars" (room-avatars k))))
            ((string= path "/api/room/recent")
             (let ((after (or (ignore-errors (parse-integer (or (hunchentoot:get-parameter "after") ""))) 0)))
               (reply 200 (obj "lines" (room-recent-said k :after after)))))
            ((string= path "/api/room/radio")
             (let ((full (room-radio-full k)))
               (reply 200 (or full (obj "status" "quiet")))))
            ((uiop:string-prefix-p "/api/room/pin-image/" path)
             (let ((pin-id (subseq path (length "/api/room/pin-image/"))))
               (multiple-value-bind (octets mime) (room-pin-image-bytes k pin-id)
                 (if octets
                     (progn
                       (setf (hunchentoot:content-type*) (or mime "image/jpeg")
                             (hunchentoot:header-out "Cache-Control") "private, max-age=3600"
                             (hunchentoot:header-out "X-Content-Type-Options") "nosniff"
                             (hunchentoot:header-out "Content-Disposition") "inline")
                       octets)
                     (reply 404 (obj "error" "no image for that pin"))))))
          ((uiop:string-prefix-p "/api/room/asset/" path)
           ;; /api/room/asset/<member>/<path>: only a member present now.
           (let* ((rest (subseq path (length "/api/room/asset/")))
                  (slash (position #\/ rest))
                  (member (and slash (subseq rest 0 slash)))
                  (file (and slash (subseq rest (1+ slash)))))
             (cond
               ((and (equal member +room-operator+) (room-present-p k +room-operator+))
                (multiple-value-bind (octets type) (%room-operator-asset file)
                  (if octets
                      (progn
                        (setf (hunchentoot:content-type*) type
                              (hunchentoot:header-out "Cache-Control") "private, max-age=300")
                        octets)
                      (reply 404 (obj "error" "no such operator asset")))))
               (t
                (let ((peer (and member (room-present-p k member) (fleet-peer k member))))
                  (if (null peer)
                      (reply 404 (obj "error" "no one by that id is in the room"))
                      (multiple-value-bind (octets type)
                          (%fleet-get-octets k peer (format nil "/room/asset?path=~a" (quri:url-encode file)))
                        (setf (hunchentoot:content-type*) type
                              (hunchentoot:header-out "Cache-Control") "private, max-age=300")
                        octets)))))))
          ((not (eq method :post)) (reply 405 (obj "error" "use POST")))
          ((string= path "/api/room/join") (reply 200 (room-join k +room-operator+)))
          ((string= path "/api/room/leave") (reply 200 (room-leave k +room-operator+)))
          ((string= path "/api/room/here") (reply 200 (room-here k +room-operator+)))
          ((string= path "/api/room/pose")
           (reply 200 (room-set-operator-pose k
                                              :x (obj-get args "x") :z (obj-get args "z")
                                              :facing (obj-get args "facing")
                                              :spot (obj-get args "spot")
                                              :posture (obj-get args "posture")
                                              :gaze (obj-get args "gaze"))))
          ((string= path "/api/room/touch")
           (reply 200 (room-operator-touch k
                                           :target (obj-get args "target")
                                           :part (obj-get args "part")
                                           :quality (obj-get args "quality"))))
          ((string= path "/api/room/bump")
           (reply 200 (room-operator-bump k
                                          :target (obj-get args "target")
                                          :part (obj-get args "part"))))
          ((string= path "/api/room/rendered")
           (reply 200 (room-report-rendered k (obj-get args "residents"))))
          ((string= path "/api/room/say") (reply 200 (room-say k +room-operator+ (obj-get args "text"))))
          ((string= path "/api/room/read-note") (reply 200 (room-read-note k +room-operator+ (obj-get args "note_id"))))
          ((string= path "/api/room/note")
           (reply 200 (room-operator-leave-note k (obj-get args "text") :spot (obj-get args "spot"))))
          ((string= path "/api/room/take-note") (reply 200 (room-take-note k +room-operator+ (obj-get args "note_id"))))
          ((string= path "/api/room/pin")
           (reply 200 (room-add-pin k +room-operator+ :caption (obj-get args "caption")
                                                      :text (obj-get args "text")
                                                      :image-data (obj-get args "image_data"))))
          ((string= path "/api/room/unpin") (reply 200 (room-remove-pin k +room-operator+ (obj-get args "pin_id"))))
            ((string= path "/api/room/examine-pin")
             (reply 200 (room-examine-pin k +room-operator+ (obj-get args "pin_id") :include-image nil)))
            (t (reply 404 (obj "error" "no such route"))))
        (room-error (e) (reply 400 (obj "error" (room-error-reason e))))))))
