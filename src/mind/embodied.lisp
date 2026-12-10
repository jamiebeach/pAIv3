(in-package #:pai-v3.mind)

;;; System-1 Embodied Agency via Typed Decisions API (bead v3-uoe).
;;;
;;; Instead of freezing in one corner between conversations (or spending full
;;; 10k-token LLM turns on aimless wandering), a lightweight periodic System-1
;;; pass asks affect-jev (~350ms, ~0.0035c) whether the agent naturally shifts
;;; posture/gaze, moves to a comfortable spot (couch, worktable, window, ...),
;;; steps out of a crowded corner, or walks over to a dynamic landmark that
;;; changed since their last look (v3-u6g).
;;;
;;; Invariants:
;;; 1. Strict mid-conversation guard: NEVER runs while any thought is queued or
;;;    running, or within quiet.grace_seconds of any operator or room turn.
;;; 2. Circadian pacing: embodied.tick_seconds (default 300s / 5m) during day &
;;;    evening, relaxing to embodied.night_tick_seconds (default 1800s / 30m)
;;;    during late-night hours (23:00-06:59 local time).
;;; 3. System-1 by default: pose shifts and spot moves execute directly via
;;;    set-body-pose (zero LLM calls, zero accidental speech). Only an explicit
;;;    check_changed_landmark decision queues a low-priority One-Loop place-nudge
;;;    (priority 25) so the agent can look if they choose.

(define-setting "embodied.enabled"
  :type :boolean :default t :group "Continuity"
  :description "Allow System-1 embodied posture/spot agency via affect-jev during idle quiet time (bead v3-uoe).")
(define-setting "embodied.tick_seconds"
  :type :integer :min 60 :max 3600 :default 300 :group "Continuity"
  :description "Interval in seconds between System-1 embodied ticks during daytime and evening (default 300s = 5 min).")
(define-setting "embodied.night_tick_seconds"
  :type :integer :min 300 :max 7200 :default 1800 :group "Continuity"
  :description "Interval in seconds between System-1 embodied ticks during late-night hours 23:00-06:59 local time (default 1800s = 30 min).")
(define-setting "embodied.profile"
  :type :string :default "affect-jev" :group "Continuity"
  :description "Decisions-compatible profile in llm.profiles used for System-1 embodied agency.")
(define-setting "embodied.timeout_seconds"
  :type :integer :min 1 :max 15 :default 6 :group "Continuity"
  :description "Deadline in seconds for the System-1 embodied decision call.")

(defvar *embodied-last-tick* (make-hash-table :test #'equal)
  "Agent-id -> universal time of last embodied tick.")
(defvar *embodied-nudged-at* (make-hash-table :test #'equal)
  "(agent-id . landmark-id) -> newest world ISO timestamp already nudged, so a
pin or note update triggers check_changed_landmark at most once until newer
content arrives.")

(defun %embodied-local-hour (kernel)
  "Current local hour (0..23) in operator's timezone, or UTC hour on fallback."
  (let* ((zone (ignore-errors (%zone kernel nil)))
         (parts (and zone (ignore-errors (%local (now) zone)))))
    (if (and (listp parts) (>= (length parts) 3))
        (third parts)
        (nth-value 2 (decode-universal-time (now) 0)))))

(defun %embodied-period (hour)
  (cond ((or (>= hour 23) (< hour 7)) "late_night")
        ((< hour 12) "morning")
        ((< hour 17) "afternoon")
        (t "evening")))

(defun %embodied-interval (kernel &optional (hour (%embodied-local-hour kernel)))
  (if (equal (%embodied-period hour) "late_night")
      (setting kernel "embodied.night_tick_seconds")
      (setting kernel "embodied.tick_seconds")))

(defun %embodied-idle-ok-p (kernel)
  "Strict mid-conversation guard: returns T only when enabled, no thought is
queued/running, and no operator or shared-room turn happened within quiet.grace_seconds."
  (let ((db (kernel-db kernel)))
    (and (eq t (ignore-errors (setting kernel "embodied.enabled")))
         (null (sql-value db "SELECT 1 FROM thoughts WHERE status IN (?1,?2) LIMIT 1" "queued" "running"))
         (let ((grace (setting kernel "quiet.grace_seconds"))
               (last-op (sql-value db "SELECT at FROM working_dialogue WHERE audience=?1 AND kind IN (?2,?3) ORDER BY event_id DESC LIMIT 1"
                                   "operator" "turn" "reply"))
               (last-rm (sql-value db "SELECT at FROM working_dialogue WHERE audience=?1 AND kind IN (?2,?3) ORDER BY event_id DESC LIMIT 1"
                                   +shared-room-audience+ "turn" "reply")))
           (and (or (null last-op) (>= (%seconds-since last-op) grace))
                (or (null last-rm) (>= (%seconds-since last-rm) grace)))))))

(defun %embodied-profile (kernel)
  (or *decision-profile*
      (let* ((name (setting kernel "embodied.profile"))
             (raw (find name (setting kernel "llm.profiles")
                        :key (lambda (x) (obj-get x "name")) :test #'equal)))
        (unless raw (error "Embodied decision profile ~s is not configured" name))
        (%profile raw))))

(defun %changed-dynamic-landmarks (kernel place room-state)
  "Return a list of (landmark-id description world-at) for dynamic landmarks in
PLACE that changed more recently than both this agent's last direct look
(spatial_landmarks.dyn_at) and the last timestamp we already nudged them for."
  (when (and (equal place +shared-room-place+) (hash-table-p room-state))
    (let ((out '())
          (aid (kernel-agent-id kernel)))
      (flet ((last-looked (lid)
               (sql-value (kernel-db kernel)
                          "SELECT dyn_at FROM spatial_landmarks WHERE place=?1 AND landmark_id=?2 LIMIT 1"
                          place lid))
             (already-handled-p (lid world-at seen-at)
               (let ((nudged (gethash (cons aid lid) *embodied-nudged-at*)))
                 (or (and seen-at (or (null world-at) (not (string> world-at seen-at))))
                     (and nudged (or (null world-at) (not (string> world-at nudged)))))))
             (newest-iso (items key)
               (let ((best nil))
                 (dolist (it items best)
                   (let ((v (and (hash-table-p it) (obj-get it key))))
                     (when (and (stringp v) (plusp (length v))
                                (or (null best) (string> v best)))
                       (setf best v)))))))
        (let* ((pins (obj-get room-state "pins"))
               (pin-at (and (listp pins) (or (newest-iso pins "pinned_at") (newest-iso pins "at"))))
               (seen-board (last-looked "bulletin_board")))
          (when (and (listp pins) pins
                     (not (already-handled-p "bulletin_board" pin-at seen-board)))
            (push (list "bulletin_board"
                        (format nil "bulletin_board has ~d pin~:p (updated since your last look)" (length pins))
                        (or pin-at (now-iso8601)))
                  out)))
        (let* ((notes (obj-get room-state "notes"))
               (note-at (and (listp notes) (newest-iso notes "left_at")))
               (seen-table (last-looked "worktable")))
          (when (and (listp notes) notes
                     (not (already-handled-p "worktable" note-at seen-table)))
            (push (list "worktable"
                        (format nil "worktable has ~d note~:p (updated since your last look)" (length notes))
                        (or note-at (now-iso8601)))
                  out))))
      (nreverse out))))

(defun %nearest-peer-distance (sx sz others)
  (let ((best nil) (who nil))
    (dolist (e others)
      (let ((ex (and (hash-table-p e) (obj-get e "x")))
            (ez (and (hash-table-p e) (obj-get e "z"))))
        (when (and (realp ex) (realp ez))
          (let ((d (hypot (- ex sx) (- ez sz))))
            (when (or (null best) (< d best))
              (setf best d who (or (obj-get e "name") (obj-get e "member") "someone")))))))
    (values best who)))

(defun %embodied-state (kernel)
  "Build the compact structured state plist (:state-obj :place :spot :spots :changed)
for the System-1 embodied decision call."
  (let* ((b (public-body-state kernel))
         (place (or (obj-get b "place") "home"))
         (spot (or (obj-get b "spot") "centre"))
         (posture (or (obj-get b "posture") "standing"))
         (gaze (or (obj-get b "gaze") "aside"))
         (activity (or (obj-get b "activity") "idle"))
         (since (obj-get b "since"))
         (dwell-min (if (stringp since) (round (/ (%seconds-since since) 60.0d0)) 0))
         (hour (%embodied-local-hour kernel))
         (period (%embodied-period hour))
         (spots (%spot-names place))
         (room-state (when (equal place +shared-room-place+)
                       (multiple-value-bind (st err) (%safe-room-call *room-state-fn* kernel)
                         (and (null err) (hash-table-p st) (eq t (obj-get st "you_are_here")) st))))
         (others (when room-state
                   (remove-if (lambda (e) (%self-member-p kernel room-state e))
                              (or (obj-get room-state "present") '()))))
         (sx (or (obj-get b "x") 0d0))
         (sz (or (obj-get b "z") 0d0))
         (changed (%changed-dynamic-landmarks kernel place room-state)))
    (multiple-value-bind (nearest-m nearest-who) (%nearest-peer-distance sx sz others)
      (multiple-value-bind (mods drives) (ignore-errors (affect-now kernel))
        (let ((st (obj "place" place
                       "current_spot" spot
                       "posture" posture
                       "gaze" gaze
                       "activity" activity
                       "dwell_minutes" dwell-min
                       "time_of_day" period
                       "local_hour" hour
                       "crowded" (if (and nearest-m (< nearest-m 0.9d0)) t :false)
                       "nearest_person" (if nearest-m (format nil "~a (~,1fm)" nearest-who nearest-m) "none")
                       "present_count" (length others)
                       "available_spots" spots
                       "changed_since_last_look" (mapcar #'second changed))))
          (when mods (setf (gethash "modulators" st) mods))
          (when drives (setf (gethash "drives" st) drives))
          (list :state-obj st :place place :spot spot :spots spots :changed changed :period period))))))

(defun %embodied-questions (spots current-spot changed)
  (let* ((action-opts (append (list "stay_as_is" "shift_pose_here" "move_to_spot")
                              (when changed (list "check_changed_landmark"))))
         (move-spots (or (remove current-spot spots :test #'string-equal) spots (list "centre")))
         (qs (obj)))
    ;; The Decisions API takes "type" "choice" with "criteria" (label -> what it
    ;; means), as every other caller sends; "choose"/"options" was answered HTTP
    ;; 400 on every tick (2026-12-09, all three agents from 21:58).
    (flet ((criteria (labels meaning)
             (let ((c (obj)))
               (dolist (l labels c) (setf (gethash l c) (funcall meaning l))))))
      (setf (gethash "action" qs)
            (obj "type" "choice"
                 "instructions" "You are the agent's low-level embodied instinct during an idle quiet moment (no active conversation). Choose what the body does now."
                 "criteria" (criteria action-opts
                                      (lambda (l)
                                        (cond ((equal l "stay_as_is") "Stay still: most common when comfortable.")
                                              ((equal l "shift_pose_here") "Subtly shift posture or gaze, staying here.")
                                              ((equal l "move_to_spot") "Move to a different spot for comfort, elbow room or the time of day.")
                                              (t "Walk over to look at a landmark that changed since the last look."))))))
      (setf (gethash "target_spot" qs)
            (obj "type" "choice"
                 "instructions" "If moving (move_to_spot), which open spot feels most natural right now given time_of_day, dwell_minutes, crowding and mood?"
                 "criteria" (criteria move-spots (lambda (l) (format nil "The spot named ~a." l)))))
      (setf (gethash "posture" qs)
            (obj "type" "choice"
                 "instructions" "What posture feels most natural right now?"
                 "criteria" (obj "standing" "Standing: when stretching, looking around, or after sitting long."
                                 "sitting" "Sitting at a seat (couch or worktable), e.g. in the evening or after standing long."
                                 "resting" "Resting on a seat, relaxed, e.g. late at night."))))
    qs))

(defun %choice-value (answers key)
  (let ((ans (and (hash-table-p answers) (obj-get answers key))))
    (and (hash-table-p ans)
         (or (obj-get ans "choice") (obj-get ans "value")))))

(defun %apply-embodied-decision (kernel ctx answers)
  "Apply the System-1 embodied decision cleanly via set-body-pose (and optional
low-priority place-nudge on check_changed_landmark). Returns the action keyword."
  (let* ((place (getf ctx :place))
         (cur-spot (getf ctx :spot))
         (changed (getf ctx :changed))
         (period (getf ctx :period))
         (action (or (%choice-value answers "action") "stay_as_is"))
         (target (%choice-value answers "target_spot"))
         (want-posture (or (%choice-value answers "posture") "standing")))
    (flet ((resolve-posture (seatp)
             (cond ((and seatp (equal want-posture "resting"))
                    (values "sitting" "resting"))
                   ((and seatp (equal want-posture "sitting"))
                    (values "sitting" (if (equal period "late_night") "resting" "idle")))
                   (t (values "standing" (if (equal period "late_night") "resting" "idle"))))))
      (cond
        ((equal action "shift_pose_here")
         (multiple-value-bind (canon x z seatp) (%spot-coords place cur-spot)
           (declare (ignore x z))
           (multiple-value-bind (pos act) (resolve-posture seatp)
             (set-body-pose kernel :place place :spot (or canon cur-spot)
                                   :posture pos :activity act
                                   :gaze (if (equal pos "sitting") "aside" "ahead"))))
         :shift-pose)
        ((and (equal action "move_to_spot") (stringp target))
         (multiple-value-bind (canon x z seatp) (%spot-coords place target)
           (declare (ignore x z))
           (when canon
             (multiple-value-bind (pos act) (resolve-posture seatp)
               (set-body-pose kernel :place place :spot canon
                                     :posture pos :activity act :gaze "ahead"))))
         :move-to-spot)
        ((and (equal action "check_changed_landmark") changed)
         (let* ((first-changed (first changed))
                (lid (first first-changed))
                (desc (second first-changed))
                (world-at (or (third first-changed) (now-iso8601))))
           (setf (gethash (cons (kernel-agent-id kernel) lid) *embodied-nudged-at*) world-at)
           (multiple-value-bind (canon x z seatp) (%spot-coords place lid)
             (declare (ignore x z seatp))
             (when canon
               (set-body-pose kernel :place place :spot canon :posture "standing" :gaze canon)))
           (ignore-errors (%face-target kernel lid))
           ;; Queue a low-priority place-nudge (pri 25) so the agent can choose
           ;; whether to call look and form a real perception (or stay quiet).
           (when (or (eq t (ignore-errors (setting kernel "loop.enabled")))
                     (eq t (ignore-errors (setting kernel "loop.events"))))
             (ignore-errors
               (queue-loop-event kernel "embodied" "place_nudge"
                                 :observation-id (format nil "nudge:~a:~a" place lid)
                                 :place place :source-tier "household"
                                 :origin "noticing"
                                 :audience (if (equal place +shared-room-place+) +shared-room-audience+ "operator")
                                 :reason (format nil "Quiet moment in ~a: ~a. You walked over to face it. Call look if you want to check what changed, or reply [[SILENT: staying quiet]] if nothing needs attention right now."
                                                 place desc)
                                 :coalesce-key (format nil "nudge:~a:~a" place lid)))))
         :check-changed-landmark)
        (t :stay-as-is)))))

(defun embodied-tick (kernel &key force)
  "Periodic System-1 embodied agency tick (bead v3-uoe). Runs at
embodied.tick_seconds (5m day/evening) or embodied.night_tick_seconds (30m late
night), strictly blocked during any active thought or conversation."
  (let* ((aid (kernel-agent-id kernel))
         (now-s (now))
         (last-s (or (gethash aid *embodied-last-tick*) 0))
         (interval (%embodied-interval kernel)))
    (when (and (or force (>= (- now-s last-s) interval))
               (%embodied-idle-ok-p kernel))
      (setf (gethash aid *embodied-last-tick*) now-s)
      (handler-case
          (let* ((ctx (%embodied-state kernel))
                 (response (decide kernel (%embodied-profile kernel)
                                   (format nil "embodied:~a:~d" aid now-s)
                                   (getf ctx :state-obj)
                                   (%embodied-questions (getf ctx :spots) (getf ctx :spot) (getf ctx :changed))
                                   :timeout (setting kernel "embodied.timeout_seconds")))
                 (answers (and (hash-table-p response) (obj-get response "answers"))))
            (when (hash-table-p answers)
              (%apply-embodied-decision kernel ctx answers)))
        (error () nil)))))

(pushnew 'embodied-tick *periodic-hooks*)
