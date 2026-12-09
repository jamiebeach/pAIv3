(in-package #:pai-v3.mind)

;;; Scheduled items (spec §5.2 "scheduled"; v2 reference
;;; src/mind/ticks/scheduler.lisp). One-off and cron reminders in the
;;; operator's time zone, as data, never code. A schedule is events; the
;;; scheduled_items projection is the list, ordered by when each is next due.
;;; The writer computes the next firing time and puts it in the event, so the
;;; reducer stays pure. Firing claims the item first (schedule.fired carries
;;; the following time), which gives at-most-once delivery as in v2.
;;;
;;; When an item is due: notify mode posts its exact text to its audience as
;;; a notice (the operator's own words, not a model's); context mode leaves
;;; it in the agent's "Coming up" slot as just happened, for the next turn to
;;; take up. Either mode also starts a thought (origin noticing) when the
;;; item asks for one.

;;; Time zones come from local-time's own IANA copy, loaded into the image so
;;; a standalone build carries them and no host path is assumed.
(local-time:reread-timezone-repository)

(define-setting "time.zone"
  :type :string :default "UTC" :group "Time"
  :validate (lambda (v) (unless (local-time:find-timezone-by-location-name v)
                          (format nil "~a is not a known time zone (use a name such as Europe/London)" v)))
  :description "The operator's time zone, for reminders and for showing times. An IANA name such as America/New_York.")

(define-setting "schedule.fired_visible_hours"
  :type :integer :min 1 :max 168 :default 24 :group "Time"
  :description "How long a reminder that has gone off stays in the Coming up slot.")

(define-event-type "schedule.added"
  :schema (("id" :string) ("kind" :string)            ; once | cron
           ("text" :string) ("mode" :string)          ; notify | context
           ("audience" :string) ("next_at" :string)
           ("cron" :string :optional) ("timezone" :string :optional)  ; "user" follows time.zone
           ("wake" :boolean :optional)                ; also start a thought when due
           ("origin" :object :optional)))
(define-event-type "schedule.fired"
  :schema (("id" :string) ("scheduled_for" :string) ("local_slot" :string)
           ("next_at" :string :optional)))            ; absent when nothing follows
(define-event-type "schedule.cancelled"
  :schema (("id" :string) ("reason" :string :optional)))
(define-event-type "schedule.rescheduled"
  :schema (("id" :string) ("next_at" :string) ("reason" :string)))

(define-projection "scheduled_items"
  :kind :inline
  :consumes ("schedule.added" "schedule.fired" "schedule.cancelled" "schedule.rescheduled")
  :tables ("CREATE TABLE IF NOT EXISTS scheduled_items (id TEXT PRIMARY KEY, kind TEXT NOT NULL, text TEXT NOT NULL, mode TEXT NOT NULL, audience TEXT NOT NULL, cron TEXT, timezone TEXT, wake INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL, next_at TEXT, last_fired_at TEXT, last_local_slot TEXT, created_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS scheduled_items_due_idx ON scheduled_items(status,next_at)"
           "CREATE INDEX IF NOT EXISTS scheduled_items_fired_idx ON scheduled_items(audience,last_fired_at)")
  :entity (lambda (e) (obj-get (event-payload e) "id"))
  :reduce (lambda (db e)
            (let ((p (event-payload e)) (type (event-type e)))
              (flet ((f (k) (obj-get p k)))
                (cond
                  ((string= type "schedule.added")
                   (sql-exec db "INSERT INTO scheduled_items(id,kind,text,mode,audience,cron,timezone,wake,status,next_at,created_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,'active',?9,?10)"
                             (f "id") (f "kind") (f "text") (f "mode") (f "audience") (f "cron")
                             (f "timezone") (if (eq t (f "wake")) 1 0) (f "next_at") (event-at e)))
                  ((string= type "schedule.fired")
                   (sql-exec db "UPDATE scheduled_items SET last_fired_at=?2,last_local_slot=?3,next_at=?4,status=CASE WHEN ?4 IS NULL THEN 'completed' ELSE status END WHERE id=?1"
                             (f "id") (f "scheduled_for") (f "local_slot") (f "next_at")))
                  ((string= type "schedule.rescheduled")
                   (sql-exec db "UPDATE scheduled_items SET next_at=?2 WHERE id=?1 AND status='active'"
                             (f "id") (f "next_at")))
                  (t
                   (sql-exec db "UPDATE scheduled_items SET status='cancelled',next_at=NULL WHERE id=?1"
                             (f "id"))))))))

;;; Time

;; How old something I wrote about myself is, said so it cannot be missed: an
;; age, the date to check it by, and a word worked out from the age, never
;; chosen by the writer (bead v3-5un; the crew's shape, 2026-11-06).
(defun written-ago (kernel iso)
  "\"written 9 days ago (Tue Oct 27) — old\" for ISO8601 time ISO; NIL when ISO is not a time."
  (let ((at (ignore-errors (local-time:timestamp-to-universal (local-time:parse-timestring iso)))))
    (when at
      ;; Whole days only, so the line changes once a day, not with every
      ;; thought, and the prompt stays cache-stable.
      ;; Calendar days in the operator's zone, not 24-hour spans: last night at
      ;; 10:35 pm read as "today" the next afternoon (an agent, 2026-11-07).
      (let ((days (or (ignore-errors (max 0 (local-days-ago kernel iso))) (floor (max 0 (- (now) at)) 86400))))
        (format nil "written ~a (~a) — ~a"
                (case days (0 "today") (1 "yesterday") (t (format nil "~d days ago" days)))
                (local-time:format-timestring nil (local-time:universal-to-timestamp at)
                                              :format '(:short-weekday " " :short-month " " :day) :timezone (%zone kernel nil))
                (cond ((< days 2) "recent") ((< days 7) "somewhat recent") ((< days 30) "old") (t "very old")))))))

(defun local-stamp (kernel iso)
  "ISO8601 time ISO as the operator's wall clock, naming the zone:
2026-10-17T00:53:00Z -> Fri 2026-10-16 20:53 EDT."
  (local-time:format-timestring
   nil (local-time:parse-timestring iso)
   :format '(:short-weekday " " (:year 4) "-" (:month 2) "-" (:day 2) " " (:hour 2) ":" (:min 2) " " :timezone)
   :timezone (%zone kernel nil)))

(defun local-days-ago (kernel iso)
  "Whole calendar days, in the operator's zone, between ISO and today: 0 today, 1 yesterday."
  (flet ((day (ts) (local-time:format-timestring nil ts :format '((:year 4) "-" (:month 2) "-" (:day 2) "T00:00:00Z")
                                                         :timezone (%zone kernel nil))))
    ;; From the system clock, (now), like every other time here.
    (round (- (parse-iso8601 (day (local-time:universal-to-timestamp (now)))) (parse-iso8601 (day (local-time:parse-timestring iso)))) 86400)))

(defun localize-dialogue (kernel rendered)
  "A dialogue line with its leading UTC stamp ([2026-10-17 00:53 web] ...)
in the operator's time. Bare UTC stamps were read as local time (both agents
did, more than once) even with the clock slot saying otherwise."
  (if (and (> (length rendered) 18) (char= #\[ (char rendered 0)) (char= #\Space (char rendered 17))
           (every #'digit-char-p (remove #\: (remove #\- (remove #\Space (subseq rendered 1 17))))))
      (let ((iso (format nil "~aT~a:00Z" (subseq rendered 1 11) (subseq rendered 12 17))))
        (or (ignore-errors (concatenate 'string "[" (local-stamp kernel iso) (subseq rendered 17)))
            rendered))
      rendered))

(defun localize-utc-times (kernel text &optional reference)
  "TEXT with each time it gives in UTC said in the operator's time instead: HH:MM,
or a range HH:MM-HH:MM, followed by UTC or \"web time\" (how dialogue stamps,
which are UTC, were copied into written memories), with a date just before it
used when there is one, else the date of REFERENCE (ISO), else today. Read-time
only: what is stored is never changed (operator, 2026-11-07: a 10:38 pm message
recalled as \"around 03:38\")."
  (if (not (stringp text))
      text
      (let ((out (make-string-output-stream)) (i 0) (n (length text))
            (zone (%zone kernel nil)))
        (labels ((digits-p (s e) (and (<= 0 s) (<= e n) (every #'digit-char-p (subseq text s e))))
                 (hhmm-p (s) (and (digits-p s (+ s 2)) (< (+ s 4) n) (char= #\: (char text (+ s 2))) (digits-p (+ s 3) (+ s 5))
                                  (or (zerop s) (not (digit-char-p (char text (1- s)))))))
                 (date-before (s) (and (>= s 11) (digits-p (- s 11) (- s 7)) (char= #\- (char text (- s 7)))
                                       (digits-p (- s 6) (- s 4)) (char= #\- (char text (- s 4))) (digits-p (- s 3) (- s 1))
                                       (member (char text (1- s)) '(#\Space #\T))
                                       (- s 11)))
                 (suffix-at (s) (loop for word in '(" UTC" "UTC" "Z" " web time")
                                      when (and (<= (+ s (length word)) n) (string-equal word text :start2 s :end2 (+ s (length word)))
                                                (or (= (+ s (length word)) n) (not (alpha-char-p (char text (+ s (length word)))))))
                                        return (+ s (length word))))
                 (local (date hhmm) (let ((at (ignore-errors (local-time:parse-timestring (format nil "~aT~a:00Z" date hhmm)))))
                                      (and at (list (local-time:format-timestring nil at :format '((:year 4) "-" (:month 2) "-" (:day 2)) :timezone zone)
                                                    (local-time:format-timestring nil at :format '((:hour 2) ":" (:min 2)) :timezone zone)
                                                    (local-time:format-timestring nil at :format '(:timezone) :timezone zone))))))
          (loop while (< i n)
                do (let* ((range-end (and (hhmm-p i) (< (+ i 5) n) (member (char text (+ i 5)) '(#\- #\–)) (hhmm-p (+ i 6)) (+ i 11)))
                          (end (and (hhmm-p i) (or (and range-end (suffix-at range-end)) (suffix-at (+ i 5)))))
                          (date-start (and end (date-before i)))
                          (date (and end (cond (date-start (subseq text date-start (+ date-start 10)))
                                               ((and (stringp reference) (>= (length reference) 10)) (subseq reference 0 10))
                                               (t (subseq (iso8601 (now)) 0 10)))))
                          (from (and end (local date (subseq text i (+ i 5)))))
                          (to (and end range-end (suffix-at range-end) (local date (subseq text (+ i 6) (+ i 11))))))
                     (if (and end from)
                         (progn
                           ;; A date written just before the time is replaced with it: the local date may differ.
                           (when date-start
                             (let ((written (get-output-stream-string out)))
                               (write-string (subseq written 0 (- (length written) (- i date-start))) out)
                               (format out "~a " (first from))))
                           (format out "~a~@[–~a~] ~a" (second from) (and to (second to)) (third from))
                           (setf i end))
                         (progn (write-char (char text i) out) (incf i)))))
          (get-output-stream-string out)))))

(defun %zone (kernel name)
  (local-time:find-timezone-by-location-name
   (if (or (null name) (string= name "user")) (setting kernel "time.zone") name)))

(defun %local (universal zone)
  "(minute hour day month year weekday) of UNIVERSAL in ZONE; weekday 0 is Sunday."
  (multiple-value-bind (ns ss mi h d mo y wd)
      (local-time:decode-timestamp (local-time:universal-to-timestamp universal) :timezone zone)
    (declare (ignore ns ss))
    (list mi h d mo y wd)))

(defun local-slot (universal zone)
  "Wall-clock minute of UNIVERSAL in ZONE, as YYYY-MM-DD HH:MM."
  (destructuring-bind (mi h d mo y wd) (%local universal zone)
    (declare (ignore wd))
    (format nil "~4,'0d-~2,'0d-~2,'0d ~2,'0d:~2,'0d" y mo d h mi)))

;;; A thought that waited (bead v3-wx6, operator 2026-11-16). A backup held two
;;; agents' schedulers for an hour; when it cleared, a queue of turns ran at
;;; once and each read as if it had just been asked. A thought starting its
;;; first step long after it was queued now says so in "Now", and the delay is
;;; recorded, so a flush after a disruption is visible from inside and after.

(define-setting "thought.late_minutes"
  :type :integer :min 1 :group "Thinking" :default 10
  :description "A thought that starts this many minutes after it was queued is told it waited, and the wait is recorded.")

(define-event-type "thought.started_late"
  :schema (("thought_id" :integer) ("queued_at" :string) ("waited_seconds" :integer)
           ("also_waiting" :integer)))

(defvar *late-recorded* (make-hash-table) "Thoughts whose late start is already recorded.")

(defun %late-start (kernel thought-id zone)
  "When THOUGHT-ID is about to take its first step well after it was queued,
the line telling it so (recording the delay once); else NIL."
  (let* ((db (kernel-db kernel))
         (row (and thought-id (sql-row db "SELECT created_at,steps FROM thoughts WHERE id=?1" thought-id))))
    (when (and row (eql 0 (second row)))
      (let* ((queued (parse-iso8601 (first row)))
             (waited (- (now) queued))
             (limit (* 60 (setting kernel "thought.late_minutes"))))
        (when (>= waited limit)
          (let ((others (or (sql-value db "SELECT count(*) FROM thoughts WHERE status='queued' AND id<>?1 AND created_at<=?2"
                                       thought-id (iso8601 (- (now) limit)))
                            0)))
            (unless (gethash thought-id *late-recorded*)
              (setf (gethash thought-id *late-recorded*) t)
              (append! kernel "thought.started_late"
                       (obj "thought_id" thought-id "queued_at" (first row)
                            "waited_seconds" waited "also_waiting" others)))
            (format nil "This thought was queued at ~a and is only starting now, ~d minutes later: something held up my thinking, so what it answers may have moved on.~[~:; ~:*~d other thoughts are waiting from the same delay.~]"
                    (subseq (local-slot queued zone) 11) (round waited 60) others)))))))

(define-slot-source :clock (kernel request max)
  ;; The time now, where the operator is. Without it a model guesses the
  ;; hour from UTC stamps and gets it wrong.
  (let* ((name (setting kernel "time.zone"))
         (zone (%zone kernel nil))
         (weekday (sixth (%local (now) zone)))
         (hour (second (%local (now) zone))) (minute (first (%local (now) zone)))
         ;; The 12-hour reading beside the 24-hour one (Gemini, the operator's probes,
         ;; 2026-11-26: at 22:21 Angel said "twenty past nine", a 24-to-12-hour
         ;; slip against her own stampless earlier replies).
         ;; No UTC clause (the operator, 2026-11-26: two clocks in one line is the
         ;; surface UTC confusion grew from; the local 24- and 12-hour pair is enough).
         (text (format nil "It is ~a, ~a (~d:~2,'0d ~a), in ~a. Times shown to you are in this zone, the zone named, unless a time says UTC."
                       (nth weekday '("Sunday" "Monday" "Tuesday" "Wednesday" "Thursday" "Friday" "Saturday"))
                       (local-slot (now) zone)
                       (let ((h (mod hour 12))) (if (zerop h) 12 h)) minute (if (< hour 12) "AM" "PM")
                       name)))
    (let ((all (format nil "~a~@[~%~a~]~@[~%~a~]~%Coming days: ~{~a~^ / ~}" text
                        (ignore-errors (%late-start kernel (getf request :thought-id) zone))
                        ;; The heartbeat's latest gap (heartbeat.lisp, loaded after this file).
                        (ignore-errors (funcall 'heartbeat-gap-line kernel zone))
                        (loop for d from 1 to 8
                              collect (destructuring-bind (mi h day mo y wd) (%local (+ (now) (* d 86400)) zone)
                                        (declare (ignore mi h y))
                                        (format nil "~:[~;tomorrow ~]~a ~a ~d"
                                                (= d 1) (nth wd '("Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat"))
                                                (nth (1- mo) '("Jan" "Feb" "Mar" "Apr" "May" "Jun" "Jul" "Aug" "Sep" "Oct" "Nov" "Dec")) day))))))
      (list (list all (+ 10 (estimate-tokens all)))))))

(defun local-to-universal (text zone)
  "Universal time of local wall time TEXT (YYYY-MM-DDTHH:MM[:SS], or with a
space) in ZONE. A Z or +HH:MM suffix names its own zone and is honoured, never
read as local time (bead v3-s4r)."
  (flet ((n (from to) (parse-integer text :start from :end to)))
    (unless (and (>= (length text) 16) (member (char text 10) '(#\T #\Space)))
      (error "~a is not a date and time such as 2026-10-12T09:30" text))
    (let* ((seconds-p (and (>= (length text) 19) (char= #\: (char text 16))))
           (end (if seconds-p 19 16))
           (end (if (and (< end (length text)) (char= #\. (char text end)))
                    (or (position-if-not #'digit-char-p text :start (1+ end)) (length text))
                    end))
           (suffix (subseq text end))
           (offset (cond ((string= suffix "") nil)
                         ((string-equal suffix "Z") 0)
                         ((and (member (char suffix 0) '(#\+ #\-))
                               (let ((digits (remove #\: (subseq suffix 1))))
                                 (and (= 4 (length digits)) (every #'digit-char-p digits)
                                      (* (if (char= #\- (char suffix 0)) -1 1)
                                         (+ (* 3600 (parse-integer digits :end 2)) (* 60 (parse-integer digits :start 2))))))))
                         (t (error "~a has a zone suffix I cannot read; give local time such as 2026-10-12T09:30" text)))))
      (if offset
          (- (encode-universal-time (if seconds-p (n 17 19) 0) (n 14 16) (n 11 13) (n 8 10) (n 5 7) (n 0 4) 0) offset)
          (local-time:timestamp-to-universal
           (local-time:encode-timestamp 0 (if seconds-p (n 17 19) 0) (n 14 16) (n 11 13)
                                        (n 8 10) (n 5 7) (n 0 4) :timezone zone))))))

;;; Cron: five fields, minute hour day month weekday, as in v2.

(defun %split (text char)
  (loop with start = 0
        for pos = (position char text :start start)
        collect (subseq text start pos)
        while pos do (setf start (1+ pos))))

(defun %cron-field (text minimum maximum &key weekday)
  "A membership vector for one field, and whether it was a bare *."
  (let ((allowed (make-array (1+ maximum) :initial-element nil)))
    (dolist (part (%split text #\,))
      (let* ((slash (position #\/ part))
             (base (if slash (subseq part 0 slash) part))
             (step (if slash (parse-integer part :start (1+ slash)) 1))
             (dash (position #\- base))
             (start (cond ((string= base "*") minimum)
                          (dash (parse-integer base :end dash))
                          (t (parse-integer base))))
             (end (cond ((string= base "*") maximum)
                        (dash (parse-integer base :start (1+ dash)))
                        (t start))))
        (when (or (<= step 0) (< start minimum) (> end maximum) (> start end))
          (error "cron field out of range: ~a" text))
        (loop for v from start to end by step
              do (setf (aref allowed (if (and weekday (= v 7)) 0 v)) t))))
    (values allowed (string= text "*"))))

(defun parse-cron (expression)
  (let ((fields (remove "" (%split (string-trim " " expression) #\Space) :test #'string=)))
    (unless (= 5 (length fields))
      (error "a cron expression has five fields: minute hour day month weekday"))
    (handler-case
        (multiple-value-bind (days day-any) (%cron-field (third fields) 1 31)
          (multiple-value-bind (weekdays weekday-any) (%cron-field (fifth fields) 0 7 :weekday t)
            (list (%cron-field (first fields) 0 59) (%cron-field (second fields) 0 23)
                  days (%cron-field (fourth fields) 1 12) weekdays day-any weekday-any)))
      (parse-error () (error "~a is not a cron expression" expression)))))

(defun cron-next (expression after zone &optional last-slot)
  "The first whole minute after universal time AFTER whose wall time in ZONE
matches EXPRESSION. LAST-SLOT, the wall-clock minute last fired, prevents a
second firing when clocks go back."
  (destructuring-bind (minutes hours days months weekdays day-any weekday-any) (parse-cron expression)
    (let ((candidate (* 60 (1+ (floor after 60))))
          (limit (+ after (* 5 366 86400))))
      (loop
        (when (> candidate limit) (error "~a never comes within five years" expression))
        (destructuring-bind (mi h d mo y wd) (%local candidate zone)
          (declare (ignore y))
          (let ((calendar (cond ((and day-any weekday-any) t)
                                (day-any (aref weekdays wd))
                                (weekday-any (aref days d))
                                (t (or (aref days d) (aref weekdays wd))))))
            (cond ((not (and calendar (aref months mo) (aref hours h)))
                   ;; Nothing this local hour can match: go to the next one.
                   (incf candidate (* 60 (- 60 mi))))
                  ((and (aref minutes mi)
                        (not (equal last-slot (local-slot candidate zone))))
                   (return candidate))
                  (t (incf candidate 60)))))))))

;;; Adding and firing

(defun %schedule-id ()
  (format nil "s-~(~36r~)-~(~36r~)" (now) (random (expt 36 4))))

(defun add-schedule (kernel text &key at in cron (mode "notify") (audience "operator") timezone wake origin)
  "Schedule TEXT: AT a local wall time, IN seconds from now, or on CRON. Returns the item's id."
  (unless (plusp (length text)) (error "a reminder needs text"))
  (unless (member mode '("notify" "context") :test #'string=)
    (error "mode is notify or context"))
  (let* ((zone (or (%zone kernel timezone) (error "~a is not a known time zone" timezone)))
         (next (cond (cron (cron-next cron (now) zone))
                     (in (if (and (integerp in) (plusp in)) (+ (now) in) (error "in must be a positive number of seconds")))
                     (at (local-to-universal at zone))
                     (t (error "say when: at, in or cron")))))
    (when (<= next (now)) (error "~a is already past" (local-slot next zone)))
    (let ((id (%schedule-id)))
      (append! kernel "schedule.added"
               (obj "id" id "kind" (if cron "cron" "once") "text" text "mode" mode
                    "audience" audience "next_at" (iso8601 next) "cron" cron
                    "timezone" (or timezone "user") "wake" (if wake t :false) "origin" origin))
      (values id next))))

(defun cancel-schedule (kernel id &optional reason)
  (unless (sql-value (kernel-db kernel) "SELECT 1 FROM scheduled_items WHERE id=?1 AND status='active' LIMIT 1" id)
    (error "nothing active is scheduled as ~a" id))
  (append! kernel "schedule.cancelled" (obj "id" id "reason" reason)))

(defun run-due-schedules (kernel &key (max 16))
  "Fire up to MAX items that are due. Each is claimed (its next time
recorded) and its delivery appended in one transaction. Returns the count."
  (let ((due (sql-rows (kernel-db kernel)
                       "SELECT id,kind,text,mode,audience,cron,timezone,wake,next_at,last_local_slot FROM scheduled_items WHERE status='active' AND next_at<=?1 ORDER BY next_at LIMIT ?2"
                       (now-iso8601) max)))
    (dolist (row due (length due))
      (destructuring-bind (id kind text mode audience cron timezone wake next-at last-slot) row
        (declare (ignore last-slot))
        ;; One bad row must not stop the rest, nor fail unseen (bead v3-899):
        ;; it retries in an hour and the operator is told.
        (handler-case (%fire-schedule kernel id kind text mode audience cron timezone wake next-at)
          (error (e)
            (let ((why (let ((s (princ-to-string e))) (subseq s 0 (min 200 (length s))))))
              (ignore-errors
               (append! kernel "schedule.rescheduled"
                        (obj "id" id "next_at" (iso8601 (+ (now) 3600)) "reason" (format nil "firing failed: ~a" why))))
              (ignore-errors
               (post-notice kernel :channel "notify" :audience "operator" :importance "high"
                                   :text (format nil "Reminder ~a (~a) failed to go off and will retry in an hour: ~a"
                                                 id (subseq text 0 (min 60 (length text))) why))))))))))

(defun operator-said-since (kernel since &key (most 6))
  "What the operator has said, in chat or on the crew forum, since ISO time
SINCE: newest last, in their time, at most MOST lines."
  (flet ((clip (line) (if (> (length line) 400) (concatenate 'string (subseq line 0 400) "...") line)))
    (let* ((since-u (parse-iso8601 since))
           (chat (loop for (text at) in (sql-rows (kernel-db kernel)
                                                  "SELECT rendered,at FROM working_dialogue WHERE audience=?1 AND event_id>?2 AND kind=?3 ORDER BY event_id DESC LIMIT ?4"
                                                  "operator" 0 "turn" 40)
                       while (string>= at since)
                       collect (cons (parse-iso8601 at) (clip (localize-dialogue kernel text)))))
           ;; The forum is the api layer's; until it is loaded there is none.
           (forum (ignore-errors
                   (loop for (name text ts) in (sql-rows (kernel-db kernel)
                                                         "SELECT author_name,text,ts FROM forum_messages WHERE author_id=?1 AND ts>=?2 ORDER BY ts DESC LIMIT ?3"
                                                         "operator" (- since-u (encode-universal-time 0 0 0 1 1 1970 0)) most)
                         for at = (+ ts (encode-universal-time 0 0 0 1 1 1970 0))
                         collect (cons at (clip (format nil "[~a forum] ~a: ~a" (local-stamp kernel (iso8601 at)) name text)))))))
      (mapcar #'cdr (last (sort (append chat forum) #'< :key #'car) most)))))

(defun premise-check (kernel created &key (what "This"))
  "When CREATED (ISO) was, what the operator has said since, and the rule:
a stored reminder or carried item states what was true when it was written,
and only the conversation since can say whether it still holds (beads v3-hej,
v3-hej.1)."
  (let ((said (ignore-errors (operator-said-since kernel created))))
    (format nil "~a was set ~a.~:[ The operator has not said anything since.~;~%What the operator has said since:~%~{  ~a~^~%~}~]~%~
Before acting on it, check whether anything since changes it: a plan that changed, a day that moved, something already done or ~
called off. If so, revise it, move it to a real date, or cancel or close it, rather than repeat it."
            what (or (ignore-errors (local-stamp kernel created)) created) said said)))

(defparameter *recheck-notify-after-hours* 6
  "A one-off notify reminder set at least this long ago, after which the
operator has spoken, is checked by a thought before it is sent.")

(defparameter +context-woke+
  "This is a note I left for myself. If it is meant for a job scheduled for later (context for that run), keep it in mind and do not do that job now: the scheduled run will do it (bead v3-upq).")

(defun %fire-schedule (kernel id kind text mode audience cron timezone wake next-at)
  (let ((created (sql-value (kernel-db kernel) "SELECT created_at FROM scheduled_items WHERE id=?1 LIMIT 1" id))
        (asked-mode mode))
    ;; A one-off message written hours ago may rest on a plan that has since
    ;; changed: when the operator has spoken since, a thought checks it first.
    (when (and created (string= mode "notify") (string= kind "once") (equal audience "operator")
               (>= (- (now) (parse-iso8601 created)) (* 3600 *recheck-notify-after-hours*))
               (ignore-errors (operator-said-since kernel created :most 1)))
      (setf mode "context" wake 1
            text (format nil "This reminder was to be sent to the operator as written: \"~a\". Send it with notify_operator (topic reminder) only if it still holds; otherwise send what is true now, or nothing." text)))
        (let* ((zone (%zone kernel timezone))
               (scheduled (parse-iso8601 next-at))
               (slot (local-slot scheduled zone))
               (following (and (string= kind "cron")
                               (ignore-errors (cron-next cron (max scheduled (now)) zone slot))))
               (specs (list (list "schedule.fired"
                                  (obj "id" id "scheduled_for" next-at "local_slot" slot
                                       "next_at" (and following (iso8601 following)))))))
          (when (string= mode "notify")
            (push (list "notice.posted" (obj "channel" "reminder" "audience" audience
                                             "text" text "importance" "reminder"))
                  specs))
          (let ((fired (first (append-batch! kernel (reverse specs)))))
            ;; A reminder going off is something noticed; the claim above
            ;; already holds, so a crash here loses the thought, never repeats it.
            (when (eql wake 1)
              (let ((prompt (format nil "It is ~a: ~a~@[~%~%~a~]~@[~%~%~a~]" slot text
                                    (and (string= asked-mode "context") +context-woke+)
                                    (and created (ignore-errors (premise-check kernel created :what "This reminder"))))))
                (if (or (eq t (ignore-errors (setting kernel "loop.enabled")))
                        (eq t (ignore-errors (setting kernel "loop.events"))))
                    (ignore-errors
                      (funcall 'queue-loop-event kernel "schedule" "due"
                               :observation-id (format nil "schedule:~a:~a" id (event-id fired))
                               :place "schedule" :source-tier "household"
                               :origin "noticing" :audience audience
                               :source-event-id (event-id fired) :reason prompt))
                    (request-thought kernel "noticing" prompt
                                     :audience audience :source-event-id (event-id fired)))))))))

;;; The Coming up slot: what has just gone off (context mode), then what is next.

(define-slot-source :scheduled (kernel request max)
  (let* ((audience (getf request :audience))
         (zone (%zone kernel nil))
         (since (iso8601 (- (now) (* 3600 (setting kernel "schedule.fired_visible_hours")))))
         (fired (sql-rows (kernel-db kernel)
                          "SELECT text,last_fired_at FROM scheduled_items WHERE audience=?1 AND last_fired_at>=?2 AND mode='context' ORDER BY last_fired_at DESC LIMIT 5"
                          audience since))
         (next (sql-rows (kernel-db kernel)
                         "SELECT text,next_at,kind FROM scheduled_items WHERE status='active' AND audience=?1 ORDER BY next_at LIMIT 10"
                         audience)))
    ;; What is next first. What has gone off follows as history, one line,
    ;; dated and aged, its request in the past: a fired runbook shown whole
    ;; kept "today" in the imperative into the next day, and a greeting at
    ;; 05:35 was met with yesterday's rebuild (an agent, 2026-11-09; the crew's
    ;; shape). Its full text reached the thought it woke; the work it names,
    ;; if still open, is the docket's or what is carried.
    (loop for line in (append
                       (mapcar (lambda (r) (format nil "~a~:[~; (repeats)~]: ~a" (local-slot (parse-iso8601 (second r)) zone)
                                                   (string= "cron" (third r)) (%reminder-gist (first r) 90)))
                               next)
                       (mapcar (lambda (r)
                                 (let ((days (or (ignore-errors (local-days-ago kernel (second r))) 0)))
                                   (format nil "Earlier, not for now: a reminder went off ~a at ~a. It asked then: \"~a\""
                                           (case days (0 "today") (1 "yesterday") (t (format nil "~d days ago" days)))
                                           (local-time:format-timestring nil (local-time:universal-to-timestamp (parse-iso8601 (second r)))
                                                                         :format '((:hour 2) ":" (:min 2) " (" :short-weekday " " :short-month " " :day ")")
                                                                         :timezone zone)
                                           (%reminder-gist (first r) 160))))
                               fired))
          collect (list line (estimate-tokens line)))))

(defun %reminder-gist (text most)
  "TEXT on one line, single-spaced, at most MOST characters."
  (let ((flat (format nil "~{~a~^ ~}" (remove "" (uiop:split-string (substitute #\Space #\Newline (remove #\Return text)) :separator " ")
                                              :test #'string=))))
    (if (> (length flat) most) (format nil "~a…" (string-right-trim " " (subseq flat 0 most))) flat)))

;;; The agent's tool

(define-tool "schedule"
  :description "Set, list or cancel reminders in the operator's time zone. Write any day in the text as a date with its weekday (Fri 2026-11-06), never a bare weekday, today or tomorrow: the text is read again later, when those words mean another day. action: add (text, and one of at: a local time like 2026-10-12T09:30, in: seconds from now, cron: five fields minute hour day month weekday; mode: notify sends the text as is, context keeps it in mind for my next turn; wake: also start a thought then; when omitted, context reminders wake and notify ones do not), list, or cancel (id)."
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" (list "add" "list" "cancel"))
                                     "text" (obj "type" "string") "at" (obj "type" "string")
                                     "in" (obj "type" "integer") "cron" (obj "type" "string")
                                     "mode" (obj "type" "string" "enum" (list "notify" "context"))
                                     "wake" (obj "type" "boolean") "id" (obj "type" "string"))
                   "required" (list "action"))
  :run (lambda (kernel id args)
         ;; A schedule is the agent's own, made while thinking privately: it is
         ;; kept, listed and fired under the same audience the thought reads as.
         ;; Keeping the stimulus's audience instead (a peer's) made schedules
         ;; that went off but never showed in the list (bead v3-qac).
         (let ((audience (thought-reading-audience (thought-row kernel id)))
               (action (obj-get args "action" "list")))
           (handler-case
               (cond
                 ((string= action "add")
                  (multiple-value-bind (sid next)
                      (add-schedule kernel (obj-get args "text" "") :at (obj-get args "at") :in (obj-get args "in")
                                                                    :cron (obj-get args "cron") :mode (obj-get args "mode" "notify")
                                                                    :audience audience :wake (let ((w (obj-get args "wake")))
                                                                            (cond ((eq w t) t) ((eq w :false) nil)
                                                                                  (t (string= (obj-get args "mode" "notify") "context"))))
                                                                    :origin (obj "principal_type" "self" "thought_id" id))
                    (format nil "Scheduled ~a for ~a (~a)." sid (local-slot next (%zone kernel nil)) (setting kernel "time.zone"))))
                 ((string= action "cancel")
                  (cancel-schedule kernel (obj-get args "id" "") "cancelled by me")
                  "Cancelled.")
                 (t
                  ;; Thinking privately, I see every schedule I hold, including any
                  ;; kept under another audience before bead v3-qac; otherwise only
                  ;; that audience's.
                  (let* ((audience (thought-reading-audience (thought-row kernel id)))
                         (rows (if (equal audience "operator")
                                   (sql-rows (kernel-db kernel)
                                             "SELECT id,text,next_at,kind,mode,audience FROM scheduled_items WHERE status=?1 ORDER BY next_at LIMIT 50" "active")
                                   (sql-rows (kernel-db kernel)
                                             "SELECT id,text,next_at,kind,mode,audience FROM scheduled_items WHERE status='active' AND audience=?1 ORDER BY next_at LIMIT 50"
                                             audience))))
                    (if rows
                        (format nil "~{~a~^~%~}"
                                (mapcar (lambda (r) (format nil "~a ~a~:[~; (repeats)~] [~a~@[, for ~a~]]: ~a" (first r)
                                                            (local-slot (parse-iso8601 (third r)) (%zone kernel nil))
                                                            (string= "cron" (fourth r)) (fifth r)
                                                            (and (not (equal "operator" (sixth r))) (sixth r)) (second r)))
                                        rows))
                        "Nothing is scheduled."))))
             (error (e) (format nil "Not scheduled: ~a" e))))))

(define-open-items "schedule" (kernel terms audience)
  (loop for (text next-at) in (sql-rows (kernel-db kernel)
                                        "SELECT text,next_at FROM scheduled_items WHERE status='active' AND audience=?1 ORDER BY next_at LIMIT 50"
                                        audience)
        when (mentions-any-p text terms)
          collect (format nil "Coming up~@[ ~a~]: ~a" (and next-at (ignore-errors (local-stamp kernel next-at))) text)))
