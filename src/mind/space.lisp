(in-package #:pai-v3.mind)

;;; Shared room perception, audience assembly & embodied tools (Phase D4, bead
;;; v3-baw.4.5; design docs/design/shared-room.md, Perception).
;;;
;;; - :where-i-am context slot: compact structured #02 shape with as_of stamp,
;;;   showing her own pose (filtered of private-tagged pieces), who is present
;;;   with verified structural role (operator vs peer; never hidden watching),
;;;   and notes as visible objects without their text.
;;; - Room tools (enter_room, leave_room, move_to, face, interact, read_note,
;;;   leave_room_note, take_note, say_in_room, stay_quiet): every tool re-reads live
;;;   body and room state at the moment of the call, never trusting the wake-time
;;;   slot. Wave 2 scopes enter/leave to the shared room ("commons") only;
;;;   private places and knocking arrive with D6.
;;; - Kernel-client hooks (*room-state-fn*, *room-join-fn*, *room-leave-fn*,
;;;   *room-say-fn*, *room-leave-note-fn*, *room-read-note-fn*, *room-take-note-fn*,
;;;   *room-interact-fn*): bound by src/api/ once the signed room client loads,
;;;   and injectable in tests without network I/O.

;; +shared-room-place+ is defined in body.lisp so context.lisp compiles cleanly.
(defparameter +shared-room-audience+ "room:commons")
(defparameter +room-quiet-log-max+ 256)

;;; Kernel-client seam (bound by src/api/ room client; nil when unconfigured)

(defvar *room-state-fn* nil
  "(lambda (kernel)) -> room state hash-table or NIL when room is unreachable/unconfigured.")
(defvar *room-join-fn* nil
  "(lambda (kernel)) -> room state hash-table on join, or signals/returns error string.")
(defvar *room-leave-fn* nil
  "(lambda (kernel &key why)) -> response object.")
(defvar *room-say-fn* nil
  "(lambda (kernel text)) -> response object with heard_by.")
(defvar *room-leave-note-fn* nil
  "(lambda (kernel text &key spot)) -> response object with note_id.")
(defvar *room-read-note-fn* nil
  "(lambda (kernel note-id)) -> response object with note_id, from, text, left_at.")
(defvar *room-take-note-fn* nil
  "(lambda (kernel note-id)) -> response object.")
(defvar *room-interact-fn* nil
  "(lambda (kernel object action)) -> response object or description string.")
(defvar *room-pin-fn* nil
  "(lambda (kernel caption &key text image-data)) -> response object with pin_id.")
(defvar *room-unpin-fn* nil
  "(lambda (kernel pin-id)) -> response object.")
(defvar *room-examine-pin-fn* nil
  "(lambda (kernel pin-id)) -> response object with caption, text, image_data.")
(defvar *room-glance-fn* nil
  "(lambda (kernel at)) -> response object with image_data (one JPEG from her own eyes), looked_at, at.")
(defvar *room-gate-status-fn* nil
  "(lambda (kernel)) -> (values used limit window-seconds capped-p), bound by src/api/room-client.lisp.")

;;; Fast-layer reflex settings (Phase D5, v3-baw.4.6; Angel #275, Aria #274).
;;; Each agent owns her own reflex toggles and listening-posture vocabulary.

(define-setting "room.reflex.enabled"
  :type :boolean :default t :group "Shared room"
  :description "When true, event-driven room reflexes (glance, listening posture) write to this agent's own body record while in the shared room.")

(define-setting "room.reflex.glance"
  :type :boolean :default t :group "Shared room"
  :description "When true, room reflexes gently shift gaze (never body facing) toward a speaker or arrival.")

(define-setting "room.reflex.listening_posture"
  :type :string :default "listening" :group "Shared room"
  :description "Posture word written to this agent's own body record when listening quietly in the shared room. Empty string leaves posture unchanged.")

;;; Receptor and bounded scratch tables (percepts + quiet-choice audit + visit memory)

(define-receptor "room"
  :sense "hearing"
  :kinds (("heard" "said" "arrived" "left")
          ("sensed" "approached" "faced-me" "sat-beside" "pin-added" "touched" "bumped")
          ("nearness" "reach" "near" "across" "approaching" "receding")
          ("quiet" "stayed-quiet" "listened-quietly" "peer-cap-reached"))
  :retention-seconds 3600)

(define-projection "room_space"
  :kind :inline
  :derivation :scratch
  :consumes ()
  :tables ("CREATE TABLE IF NOT EXISTS room_quiet_log (id INTEGER PRIMARY KEY AUTOINCREMENT, thought_id INTEGER, audience TEXT NOT NULL, kind TEXT NOT NULL, reason TEXT NOT NULL, snapshot TEXT NOT NULL, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS room_quiet_log_thought_idx ON room_quiet_log(thought_id,id)"
           "CREATE INDEX IF NOT EXISTS room_quiet_log_audience_idx ON room_quiet_log(audience,id)"
           "CREATE TABLE IF NOT EXISTS room_visit_state (room TEXT PRIMARY KEY, started_at TEXT NOT NULL, participants TEXT NOT NULL, turns INTEGER NOT NULL DEFAULT 0)"
           "CREATE TABLE IF NOT EXISTS room_glance_images (image_id TEXT PRIMARY KEY, expires_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS room_glance_images_exp_idx ON room_glance_images(expires_at)")
  :reduce (lambda (db e) (declare (ignore db e))))

(defparameter *room-glance-ttl-seconds* 900
  "Seconds an examined bulletin-board glance image stays in the blob store before expiring (seeing vs keeping).")

(defun prune-room-glance-images (kernel)
  "Drop expired ephemeral room-glance images from the blob store unless kept/generated/operator-seen."
  (let* ((db (kernel-db kernel))
         (rows (sql-rows db "SELECT image_id FROM room_glance_images WHERE expires_at<=?1 LIMIT 32" (now-iso8601))))
    (dolist (r rows)
      (let ((id (first r)))
        (unless (sql-value db "SELECT 1 FROM seen_images WHERE image_id=?1 AND audience='operator' LIMIT 1" id)
          (ignore-errors (sql-exec (%image-db kernel) "DELETE FROM images WHERE id=?1" id)))
        (sql-exec db "DELETE FROM room_glance_images WHERE image_id=?1" id)))))

(pushnew 'prune-room-glance-images *periodic-hooks*)

(defun %room-shareable-image-p (kernel image-id)
  "Whether IMAGE-ID may go on the shared board: one she made, or one she met
in the room. Never by the thought's audience: %reference-allowed-p lets an
operator thought use any picture, and a chat with the operator is exactly
where private photos are (Dagney, 2026-11-29)."
  (and (sql-value (kernel-db kernel)
                  "SELECT 1 FROM seen_images WHERE image_id=?1 AND (audience=?2 OR how=?3) LIMIT 1"
                  image-id +shared-room-audience+ "made")
       t))

;;; Reading a peer's note, examining a bulletin pin, or listening to room objects
;;; (e.g. radio) brings outside content into a thought, withholding code tools.
(pushnew (lambda () (list "read_note" "interact" "examine_pin" "look")) *outside-tool-sources*)

(defun %room-glance-into-thought (kernel thought-id data-url from caption)
  "Put DATA-URL, a picture met in the room, in front of THOUGHT-ID as a glance:
stored only for *room-glance-ttl-seconds* unless she already kept it, seen in
the room's audience (so the board can take it), looked at by this thought.
Returns the image id."
  (prune-room-glance-images kernel)
  (let* ((id (store-image kernel data-url))
         (already-kept (sql-value (kernel-db kernel) "SELECT 1 FROM seen_images WHERE image_id=?1 AND audience='operator' LIMIT 1" id)))
    (unless already-kept
      (sql-exec (kernel-db kernel)
                "INSERT INTO room_glance_images(image_id,expires_at) VALUES(?1,?2) ON CONFLICT(image_id) DO UPDATE SET expires_at=excluded.expires_at"
                id (iso8601 (+ (now) *room-glance-ttl-seconds*))))
    (append! kernel "image.seen" (obj "image_id" id "audience" +shared-room-audience+ "how" "posted" "from" from "caption" caption))
    (when thought-id (append! kernel "image.looked" (obj "image_id" id "thought_id" thought-id)))
    id))

;;; Helpers

(defun %room-token (value &optional (fallback "room"))
  "Sanitize VALUE to a short lowercase percept token."
  (let* ((raw (string-downcase (string-trim '(#\Space #\Tab #\Newline) (if (stringp value) value (princ-to-string (or value ""))))))
         (clean (with-output-to-string (o)
                  (loop for c across raw
                        for n from 0 below 48
                        when (or (char<= #\a c #\z) (char<= #\0 c #\9) (find c "._:-"))
                          do (write-char c o)))))
    (if (and (plusp (length clean)) (alphanumericp (char clean 0)))
        clean
        fallback)))

(defun %safe-room-call (fn kernel &rest args)
  "Invoke room client hook FN, returning (values result error-string)."
  (if (null fn)
      (values nil "The shared room link is not configured on this kernel.")
      (handler-case (values (apply fn kernel args) nil)
        (error (e) (values nil (princ-to-string e))))))

(defun %heading-label (radians)
  "Human-readable cardinal bearing for RADIANS (0 = +Z/south, pi/2 = +X/east)."
  (let* ((r (mod (or radians 0d0) (* 2 pi)))
         (deg (mod (round (* r (/ 180d0 pi))) 360)))
    (cond ((or (< deg 23) (>= deg 338)) "south")
          ((< deg 68) "southeast")
          ((< deg 113) "east")
          ((< deg 158) "northeast")
          ((< deg 203) "north")
          ((< deg 248) "northwest")
          ((< deg 293) "west")
          (t "southwest"))))

(defun %spot-coords (place spot-name)
  (let ((s (and spot-name (assoc spot-name (cdr (assoc place *places* :test #'equal)) :test #'string-equal))))
    (when s (values (first s) (second s) (third s) (member :seat s)))))

(defun %distance-2d (x1 z1 x2 z2)
  (sqrt (+ (expt (- (or x2 0d0) (or x1 0d0)) 2)
           (expt (- (or z2 0d0) (or z1 0d0)) 2))))

(defun %hhmm (kernel iso)
  (let ((stamp (and (stringp iso) (ignore-errors (local-stamp kernel iso)))))
    (cond ((and (stringp stamp) (>= (length stamp) 20))
           (subseq stamp 15 20))
          ((and (stringp iso) (>= (length iso) 16))
           (subseq iso 11 16))
          (t ""))))

(defun %member-role (entry)
  "Structural speaker/member role from verified payload: \"operator\" or \"peer\"."
  (let ((role (and (hash-table-p entry) (obj-get entry "role")))
        (member (and (hash-table-p entry) (obj-get entry "member"))))
    (if (or (equal role "operator") (equal member "operator")) "operator" "peer")))

(defun %fallback-to-home (kernel)
  "Room unreachable or membership lapsed: return her own body record to home."
  (set-body-pose kernel :place "home" :spot "centre" :activity "idle" :posture "standing" :gaze "aside"))

;;; Visit tracking (her own dated scene memory when she leaves the room)

(defun %visit-start (kernel room participants)
  (let ((at (iso8601 (now)))
        (names (remove-duplicates (remove-if-not #'stringp participants) :test #'string=)))
    (bt:with-recursive-lock-held ((pai-v3.kernel::kernel-lock kernel))
      (sql-exec (kernel-db kernel)
                "INSERT INTO room_visit_state(room,started_at,participants,turns) VALUES(?1,?2,?3,0) ON CONFLICT(room) DO UPDATE SET started_at=excluded.started_at,participants=excluded.participants,turns=0"
                room at (json-encode names)))))

(defun %visit-note-participant (kernel room name &key spoken)
  (when (and (stringp name) (plusp (length name)))
    (bt:with-recursive-lock-held ((pai-v3.kernel::kernel-lock kernel))
      (let ((row (sql-row (kernel-db kernel) "SELECT started_at,participants,turns FROM room_visit_state WHERE room=?1 LIMIT 1" room)))
        (if row
            (let* ((existing (or (ignore-errors (json-parse (second row))) '()))
                   (merged (if (member name existing :test #'string=) existing (append existing (list name))))
                   (turns (+ (or (third row) 0) (if spoken 1 0))))
              (sql-exec (kernel-db kernel) "UPDATE room_visit_state SET participants=?2,turns=?3 WHERE room=?1"
                        room (json-encode merged) turns))
            (sql-exec (kernel-db kernel) "INSERT INTO room_visit_state(room,started_at,participants,turns) VALUES(?1,?2,?3,?4)"
                      room (iso8601 (now)) (json-encode (list name)) (if spoken 1 0)))))))

(defun %visit-close-and-remember (kernel room room-label)
  "Close the active visit for ROOM and form one dated visit memory on this kernel."
  (let ((row (sql-row (kernel-db kernel) "SELECT started_at,participants,turns FROM room_visit_state WHERE room=?1 LIMIT 1" room)))
    (bt:with-recursive-lock-held ((pai-v3.kernel::kernel-lock kernel))
      (sql-exec (kernel-db kernel) "DELETE FROM room_visit_state WHERE room=?1" room))
    (when row
      (destructuring-bind (started-iso participants-json turns) row
        (let* ((ended-iso (iso8601 (now)))
               (start-stamp (or (ignore-errors (local-stamp kernel started-iso)) started-iso))
               (end-stamp (or (ignore-errors (local-stamp kernel ended-iso)) ended-iso))
               (people (remove-if-not #'stringp (or (ignore-errors (json-parse participants-json)) '())))
               (content (format nil "Visited ~a from ~a to ~a. ~a (~d spoken ~:*~[turns~;turn~:;turns~] heard)."
                                (or room-label room) start-stamp end-stamp
                                (if people
                                    (format nil "Present during the visit: ~{~a~^, ~}." people)
                                    "The room was empty while I was there.")
                                (or turns 0))))
          (form-memory kernel :kind "visit" :content content :sensitivity "peers"
                       :owner "self" :strength 0.55d0 :topic "shared-room"))))))

;;; Quiet-decision audit log (D4 stay_quiet + D5 listen_quietly)

(defun %record-quiet-decision (kernel thought-id audience kind reason snapshot-obj)
  (let ((at (iso8601 (now)))
        (snap-json (json-encode (or snapshot-obj (obj)))))
    (bt:with-recursive-lock-held ((pai-v3.kernel::kernel-lock kernel))
      (sql-exec (kernel-db kernel)
                "INSERT INTO room_quiet_log(thought_id,audience,kind,reason,snapshot,at) VALUES(?1,?2,?3,?4,?5,?6)"
                thought-id (or audience +shared-room-audience+) kind reason snap-json at)
      (let ((id (sql-value (kernel-db kernel) "SELECT last_insert_rowid()")))
        (sql-exec (kernel-db kernel) "DELETE FROM room_quiet_log WHERE id<=?1" (- id +room-quiet-log-max+))))
    (emit-percept kernel "room" "quiet" kind
                  :subject (if thought-id (format nil "t~d" thought-id) "-")
                  :salience 0.25d0)))

(defun room-quiet-p (kernel thought-id)
  "True when THOUGHT-ID called stay_quiet."
  (and thought-id
       (sql-value (kernel-db kernel)
                  "SELECT 1 FROM room_quiet_log WHERE thought_id=?1 AND kind='stayed-quiet' LIMIT 1"
                  thought-id)
       t))

(defun room-quiet-log (kernel &key audience (limit 20))
  "Recent quiet decisions (stay_quiet / listen_quietly), newest first."
  (let* ((cap (max 1 (min limit +room-quiet-log-max+)))
         (rows (if audience
                   (sql-rows (kernel-db kernel)
                             "SELECT id,thought_id,audience,kind,reason,snapshot,at FROM room_quiet_log WHERE audience=?1 ORDER BY id DESC LIMIT ?2"
                             audience cap)
                   (sql-rows (kernel-db kernel)
                             "SELECT id,thought_id,audience,kind,reason,snapshot,at FROM room_quiet_log WHERE id>0 ORDER BY id DESC LIMIT ?1"
                             cap))))
    (loop for (id tid aud kind reason snap at) in rows
          collect (list :id id :thought-id tid :audience aud :kind kind :reason reason
                        :snapshot (or (ignore-errors (json-parse snap)) (obj)) :at at))))

;;; Live room snapshot (shared by :where-i-am, stay_quiet audit, and acting tools)

(defun %live-room-snapshot (kernel &key fetch-room)
  "Read live public body state and (when in the shared room or FETCH-ROOM) live
room state. Returns (values body room-state room-err)."
  (let* ((body (public-body-state kernel))
         (place (obj-get body "place")))
    (if (or fetch-room (equal place +shared-room-place+))
        (multiple-value-bind (state err) (%safe-room-call *room-state-fn* kernel)
          (values body state err))
        (values body nil nil))))

(defun %relative-bearing-label (self-x self-z self-facing other-x other-z)
  "Deterministic egocentric FOV label (Tier A spatial sight, zero inference):
ahead, ahead-left, ahead-right, left, right, or behind."
  (let* ((dx (- (or other-x 0d0) (or self-x 0d0)))
         (dz (- (or other-z 0d0) (or self-z 0d0)))
         (d (sqrt (+ (* dx dx) (* dz dz)))))
    (when (>= d 0.05d0)
      (let* ((world (atan dx dz))
             (rel (atan (sin (- world (or self-facing 0d0)))
                        (cos (- world (or self-facing 0d0)))))
             (abs-rel (abs rel)))
        (cond ((<= abs-rel 0.44d0) "ahead")
              ((<= abs-rel 1.05d0) (if (plusp rel) "ahead-left" "ahead-right"))
              ((<= abs-rel 2.00d0) (if (plusp rel) "left" "right"))
              (t "behind"))))))

(defun %facing-toward-p (other-x other-z other-facing self-x self-z)
  "True when OTHER's facing points within ~40 degrees of SELF."
  (when (and (realp other-x) (realp other-z) (realp other-facing))
    (let* ((dx (- (or self-x 0d0) other-x))
           (dz (- (or self-z 0d0) other-z))
           (d (sqrt (+ (* dx dx) (* dz dz)))))
      (when (>= d 0.05d0)
        (let* ((toward (atan dx dz))
               (diff (abs (atan (sin (- toward other-facing))
                                (cos (- toward other-facing))))))
          (<= diff 0.70d0))))))

(defun %surface-contact-label (spot posture)
  "Zero-cost environmental surface contact derived from her own spot & posture."
  (cond ((equal posture "sitting")
         (cond ((equal spot "couch") "couch")
               ((member spot '("worktable" "chair") :test #'equal) "chair")
               (t "seat")))
        ((equal posture "away") nil)
        (t "floor")))

(defun %format-present-line (kernel self-x self-z self-facing entry &optional self-name)
  (let* ((name (or (obj-get entry "name") (obj-get entry "member") "Someone"))
         (role (%member-role entry))
         (spot (obj-get entry "spot"))
         (ex (obj-get entry "x"))
         (ez (obj-get entry "z"))
         (dist-num (when (and (realp ex) (realp ez))
                     (%distance-2d self-x self-z ex ez)))
         (dist (when dist-num (format nil "~,1fm" dist-num)))
         (band (when dist-num
                 (cond ((<= dist-num 1.10d0) "reach")
                       ((<= dist-num 2.20d0) "near")
                       (t "across"))))
         (in-view (when (and (realp ex) (realp ez))
                    (%relative-bearing-label self-x self-z self-facing ex ez)))
         (within-reach (and dist-num (<= dist-num 1.1d0)))
         (raw-facing (obj-get entry "facing"))
         (facing (cond ((stringp raw-facing) raw-facing)
                       ((realp raw-facing) (%heading-label raw-facing))
                       (t nil)))
         (facing-you (%facing-toward-p ex ez raw-facing self-x self-z))
         (facing-others (let ((ft (obj-get entry "facing_toward")))
                          (when (listp ft)
                            (remove-if (lambda (n)
                                         (or (not (stringp n))
                                             (zerop (length n))
                                             (and (stringp self-name) (string-equal n self-name))))
                                       ft))))
         (posture (let ((p (obj-get entry "posture"))) (and (stringp p) p)))
         (wearing (let ((w (obj-get entry "wearing"))) (and (stringp w) (plusp (length w)) w)))
         (gaze (let ((g (obj-get entry "gaze"))) (and (stringp g) g)))
         (since (%hhmm kernel (obj-get entry "since"))))
    (with-output-to-string (o)
      (format o "- ~a (~a)" name role)
      (when (or (stringp spot) dist in-view facing posture wearing gaze)
        (write-string " |" o))
      (when (stringp spot) (format o " spot=~a" spot))
      (when in-view (format o " view=~a" in-view))
      (when dist (format o " dist=~a" dist))
      (when band (format o " band=~a" band))
      (when within-reach (write-string " within_reach" o))
      (when facing-you (write-string " facing_you" o))
      (when facing-others (format o " facing_toward=~{~a~^,~}" facing-others))
      (when facing (format o " facing=~a" facing))
      (when posture (format o " posture=~a" posture))
      (when wearing (format o " wearing=[~a]" wearing))
      (when gaze (format o " gaze=~a" gaze))
      (when (plusp (length since)) (format o " | since=~a" since)))))

(defvar *room-sensations-lock* (bt:make-lock "room-sensations"))
(defvar *room-sensations* (make-hash-table :test #'equal)
  "Ephemeral per-agent ring of recent room tactile episodes (touched/bumped)
shown in :where-i-am so residents always see recent contact in their turn
context even during active conversation or notice cooldown. Zero ledger writes.")
(defvar *room-episode-seq* (make-hash-table :test #'equal)
  "Ephemeral per-agent monotonic episode counter (e1, e2, ...).")
(defparameter *room-sensation-ttl-seconds* 180)
(defparameter *room-sensation-max* 6)
(defparameter *room-open-question-ttl-seconds* 120
  "Seconds a scratch open question stays open before lazy expiry on ingest/render.")

(defun %expire-room-questions-locked (aid now-s)
  "Lazily expire any :open scratch questions past :expires-at (nothing ticks;
expiry never wakes a thought). Must be called under *room-sensations-lock*.
Returns number of newly expired questions."
  (let ((expired 0))
    (dolist (e (gethash aid *room-sensations*))
      (let ((oq (getf e :open-question)))
        (when (and oq (eq (getf oq :status) :open)
                   (>= now-s (or (getf oq :expires-at) 0)))
          (setf (getf oq :status) :expired)
          (incf expired))))
    expired))

(defun %record-expired-questions (kernel count)
  (dotimes (i (or count 0))
    (declare (ignore i))
    (record-perceptor-outcome kernel "tactile" "expired")))

(defun %record-room-sensation (kernel delta who part quality &key mover origin-class)
  "Fold a tactile room contact into the ephemeral per-agent episode ring
(zero ledger writes). Repeated hits from the same WHO + DELTA + PART within 15s
aggregate into one situated episode (id, count, first-at, last-at, origin-class).
Returns the episode id (e.g. \"e1\")."
  (when (member delta '("touched" "bumped") :test #'equal)
    (let* ((aid (kernel-agent-id kernel))
           (now-s (now))
           (who-s (or who "someone"))
           (part-s (or part "shoulder"))
           (qual-s (or quality "gentle"))
           (orig (or origin-class
                     (cond (mover "self-generated")
                           ((and (equal delta "bumped") (equal part-s "back")) "external-unexpected")
                           (t "external-anticipated"))))
           (expired 0)
           (ep-id nil))
      (bt:with-lock-held (*room-sensations-lock*)
        (setf expired (%expire-room-questions-locked aid now-s))
        (let* ((cur (gethash aid *room-sensations*))
               (fresh (remove-if (lambda (e) (> (- now-s (getf e :at)) *room-sensation-ttl-seconds*)) cur))
               (existing (find-if (lambda (e)
                                    (and (equal (getf e :delta) delta)
                                         (equal (getf e :who) who-s)
                                         (equal (getf e :part) part-s)
                                         (<= (- now-s (getf e :at)) 15)))
                                  fresh)))
          (if existing
              (let* ((id (or (getf existing :id)
                             (format nil "e~d" (incf (gethash aid *room-episode-seq* 0)))))
                     (merged (list :id id :delta delta :who who-s :part part-s :quality qual-s
                                   :mover mover :origin-class orig
                                   :open-question (getf existing :open-question)
                                   :count (1+ (or (getf existing :count) 1))
                                   :first-at (or (getf existing :first-at) (getf existing :at))
                                   :at now-s)))
                (setf (gethash aid *room-sensations*)
                      (cons merged (remove existing fresh :test #'eq))
                      ep-id id))
              (let* ((id (format nil "e~d" (incf (gethash aid *room-episode-seq* 0))))
                     (entry (list :id id :delta delta :who who-s :part part-s :quality qual-s
                                  :mover mover :origin-class orig
                                  :open-question nil
                                  :count 1 :first-at now-s :at now-s))
                     (next (cons entry fresh)))
                (setf (gethash aid *room-sensations*)
                      (subseq next 0 (min (length next) *room-sensation-max*))
                      ep-id id)))))
      (%record-expired-questions kernel expired)
      ep-id)))

(defun %latest-room-episode-id (kernel)
  "Return the most recent tactile episode id for KERNEL, or NIL."
  (bt:with-lock-held (*room-sensations-lock*)
    (let ((first-ep (first (gethash (kernel-agent-id kernel) *room-sensations*))))
      (and first-ep (getf first-ep :id)))))

(defun %open-room-question (kernel episode-id &key (kind "contact-intent") (decision "observe-or-resume") who ttl)
  "Attach a scratch open-question decision pointer to EPISODE-ID (never called on
:somatic-only episodes; never wakes a thought; never replaces concern raising)."
  (when (and (stringp episode-id) (plusp (length episode-id)))
    (let* ((aid (kernel-agent-id kernel))
           (now-s (now))
           (life (max 5 (or ttl *room-open-question-ttl-seconds*)))
           (expired 0)
           (opened nil))
      (bt:with-lock-held (*room-sensations-lock*)
        (setf expired (%expire-room-questions-locked aid now-s))
        (let ((ep (find episode-id (gethash aid *room-sensations*) :key (lambda (e) (getf e :id)) :test #'equal)))
          (when (and ep (null (getf ep :open-question)))
            (let ((oq (list :id (format nil "oq:~a:~a" episode-id kind)
                            :episode-id episode-id
                            :kind kind
                            :decision decision
                            :who (or who (getf ep :who))
                            :status :open
                            :opened-at now-s
                            :expires-at (+ now-s life))))
              (setf (getf ep :open-question) oq
                    opened oq)))))
      (%record-expired-questions kernel expired)
      opened)))

(defun %resolve-room-questions (kernel &key who speaker)
  "Cheaply resolve matching :open scratch questions (e.g. on subsequent speech
from WHO/SPEAKER or when she calls look) without invoking a model. Records
\"resolved-without-model\" on the \"perceptor\" receptor."
  (let* ((aid (kernel-agent-id kernel))
         (now-s (now))
         (expired 0)
         (resolved 0))
    (bt:with-lock-held (*room-sensations-lock*)
      (setf expired (%expire-room-questions-locked aid now-s))
      (dolist (e (gethash aid *room-sensations*))
        (let ((oq (getf e :open-question)))
          (when (and oq (eq (getf oq :status) :open)
                     (or (and (null who) (null speaker))
                         (and (stringp who) (string-equal who (or (getf oq :who) "")))
                         (and (stringp speaker) (string-equal speaker (or (getf oq :who) "")))))
            (setf (getf oq :status) :resolved)
            (incf resolved)))))
    (%record-expired-questions kernel expired)
    (dotimes (i resolved)
      (declare (ignore i))
      (record-perceptor-outcome kernel "tactile" "resolved-without-model"))
    resolved))

(defun %active-room-questions (kernel)
  "Return currently :open (unexpired) scratch questions for KERNEL, newest first.
Lazily expires any overdue questions on read without waking a thought."
  (let ((aid (kernel-agent-id kernel))
        (now-s (now))
        (expired 0)
        (open '()))
    (bt:with-lock-held (*room-sensations-lock*)
      (setf expired (%expire-room-questions-locked aid now-s))
      (setf open
            (loop for e in (gethash aid *room-sensations*)
                  for oq = (getf e :open-question)
                  when (and oq (eq (getf oq :status) :open))
                    collect oq)))
    (%record-expired-questions kernel expired)
    open))

;;; What the room drew (v3-byw.14; the operator, Aria and Angel, 2026-12-04).
;;; The room reports how it actually drew her body. When that differs from her
;;; own state, one dated record names it as the room's claim and which side
;;; looks wrong (or "undetermined"), and a line shows in Where I am until they
;;; agree again, when a second record closes it. Nothing is written or shown
;;; while they agree. Kept in RAM: after a restart the next report decides again.

(define-event-type "body.render_mismatch"
  :schema (("room_claim" :string) ("own_state" :string) ("looks_wrong" :string)))

(define-event-type "body.render_agreed"
  :schema (("room_claim" :string)))

(defvar *room-render* (make-hash-table :test #'equal)
  "Agent id -> the open mismatch: (:claim :own :looks-wrong :since), or absent.")
(defvar *room-render-lock* (bt:make-lock "room-render"))

(defun %render-token (v)
  (and (stringp v) (< 0 (length v) 33)
       (every (lambda (c) (or (alphanumericp c) (find c "_-"))) v)
       v))

(defun %render-looks-wrong (room-spot room-posture own-spot own-posture)
  "Which side of a mismatch is physically impossible, when one is."
  (flet ((impossible (spot posture)
           (and (equal posture "sitting") (not (member :seat (%spot +shared-room-place+ spot))))))
    (cond ((impossible room-spot room-posture) "room (sitting where there is no seat)")
          ((impossible own-spot own-posture) "mine (sitting where there is no seat)")
          (t "undetermined"))))

(defun note-room-render (kernel &key spot posture)
  "The room's report of how it drew her body: SPOT and POSTURE. Returns
:mismatch when a new difference is recorded, :agreed when an open one closes,
else NIL."
  (let ((spot (%render-token spot)) (posture (%render-token posture))
        (aid (kernel-agent-id kernel)))
    (unless (and spot posture) (return-from note-room-render nil))
    (let* ((b (public-body-state kernel))
           (own-spot (or (%render-token (obj-get b "spot")) "centre"))
           (own-posture (or (%render-token (obj-get b "posture")) "standing"))
           (claim (format nil "~a at ~a" posture spot))
           (own (format nil "~a at ~a" own-posture own-spot))
           (open (bt:with-lock-held (*room-render-lock*) (gethash aid *room-render*))))
      (unless (equal (obj-get b "place") +shared-room-place+) (return-from note-room-render nil))
      (cond
        ((and (equal spot own-spot) (equal posture own-posture))
         (when open
           (bt:with-lock-held (*room-render-lock*) (remhash aid *room-render*))
           (ignore-errors (append! kernel "body.render_agreed" (obj "room_claim" claim)))
           :agreed))
        ((and open (equal claim (getf open :claim)) (equal own (getf open :own))) nil)
        (t
         (let ((looks (%render-looks-wrong spot posture own-spot own-posture)))
           (bt:with-lock-held (*room-render-lock*)
             (setf (gethash aid *room-render*)
                   (list :claim claim :own own :looks-wrong looks :since (iso8601 (now)))))
           (ignore-errors (append! kernel "body.render_mismatch"
                                   (obj "room_claim" claim "own_state" own "looks_wrong" looks)))
           :mismatch))))))

(defun %room-render-line (kernel)
  (let ((open (bt:with-lock-held (*room-render-lock*) (gethash (kernel-agent-id kernel) *room-render*))))
    (when open
      (format nil "room_draws_you: ~a (the room's claim; your state: ~a; since ~a; looks wrong: ~a)"
              (getf open :claim) (getf open :own)
              (or (ignore-errors (local-stamp kernel (getf open :since))) (getf open :since))
              (getf open :looks-wrong)))))

(defun %recent-room-sensations (kernel)
  (let* ((aid (kernel-agent-id kernel))
         (now-s (now))
         (expired 0)
         (items (bt:with-lock-held (*room-sensations-lock*)
                  (setf expired (%expire-room-questions-locked aid now-s))
                  (let* ((cur (gethash aid *room-sensations*))
                         (fresh (remove-if (lambda (e) (> (- now-s (getf e :at)) *room-sensation-ttl-seconds*)) cur)))
                    (setf (gethash aid *room-sensations*) fresh)
                    fresh))))
    (%record-expired-questions kernel expired)
    (loop for e in items
          for ep-id = (getf e :id)
          for at-s = (getf e :at)
          for age = (max 0 (- now-s at-s))
          for cnt = (or (getf e :count) 1)
          for phase = (cond ((<= age 8) "active")
                            ((<= age 20) "orienting")
                            (t "resolved"))
          for orig = (or (getf e :origin-class) "external-anticipated")
          for stamp = (let ((iso (iso8601 at-s)))
                        (or (ignore-errors (local-stamp kernel iso)) iso))
          for who = (getf e :who)
          for part = (getf e :part)
          for qual = (getf e :quality)
          for mult = (if (> cnt 1) (format nil " x~d" cnt) "")
          for tag = (if ep-id (format nil "~a, ~a, ~a" ep-id orig phase) (format nil "~a, ~a" orig phase))
          collect (cond
                    ((and (equal (getf e :delta) "bumped") (getf e :mover))
                     (format nil "you bumped into ~a (~a)~a [~a] at ~a (~ds ago)" who part mult tag stamp age))
                    ((equal (getf e :delta) "bumped")
                     (format nil "~a bumped your ~a~a [~a] at ~a (~ds ago)" who part mult tag stamp age))
                    ((and (equal qual "brush") (equal part "hair"))
                     (format nil "~a brushed your hair~a [~a] at ~a (~ds ago)" who mult tag stamp age))
                    ((equal qual "tap")
                     (format nil "~a tapped your ~a~a [~a] at ~a (~ds ago)" who part mult tag stamp age))
                    (t
                     (format nil "~a gently touched your ~a~a [~a] at ~a (~ds ago)" who part mult tag stamp age))))))

(defun render-where-i-am (kernel &key audience)
  "Compact #02 structured 'Where I am' block with as_of stamp.
At home: shows her own home pose (private-filtered when AUDIENCE is not operator).
In the shared room: reads live room state; if unreachable or membership lapsed,
resets her own body back to home cleanly (failure invariant)."
  (let* ((now-iso (iso8601 (now)))
         (stamp (or (ignore-errors (local-stamp kernel now-iso)) now-iso))
         (self-id (kernel-agent-id kernel))
         (b (public-body-state kernel))
         (place (or (obj-get b "place") "home")))
    (flet ((self-line (body)
             (let* ((spot (or (let ((s (obj-get body "spot"))) (and (stringp s) s)) "centre"))
                    (x (or (obj-get body "x") 0d0))
                    (z (or (obj-get body "z") 0d0))
                    (facing (let ((f (obj-get body "facing")))
                              (if (realp f) (%heading-label f) (or f "south"))))
                    (posture (or (obj-get body "posture") "standing"))
                    (surface (%surface-contact-label spot posture))
                    (wearing (or (obj-get body "wearing") ""))
                    (gaze (or (obj-get body "gaze") "aside")))
               (format nil "self: spot=~a pos=(~,1f,~,1f) facing=~a posture=~a~@[ surface=~a~] wearing=[~a] gaze=~a"
                       spot x z facing posture surface wearing gaze))))
      (if (not (equal place +shared-room-place+))
          (format nil "place: ~a | as_of: ~a~%~a" place stamp (self-line b))
          (multiple-value-bind (state err) (%safe-room-call *room-state-fn* kernel)
            (cond
              ((or err (not (hash-table-p state)) (not (eq t (obj-get state "you_are_here"))))
               ;; Room down or membership expired -> her own kernel puts her back home.
               (%fallback-to-home kernel)
               (let ((home-b (public-body-state kernel)))
                 (format nil "place: home | as_of: ~a | note: shared room unavailable, back at home~%~a"
                         stamp (self-line home-b))))
              (t
               (let* ((room-name (or (obj-get state "room") "the shared room"))
                      (light (let ((l (obj-get state "light"))) (and (stringp l) l)))
                      (outside (let ((atmo (obj-get state "atmosphere")))
                                 (when (hash-table-p atmo)
                                   (let ((lbl (let ((w (obj-get atmo "weather_label")))
                                                (and (stringp w) (plusp (length w)) w)))
                                         (temp (let ((v (obj-get atmo "temp_c")))
                                                 (and (realp v) (format nil "~d°C" (round v))))))
                                     (cond ((and lbl temp) (format nil "~a, ~a" lbl temp))
                                           (lbl lbl)
                                           (temp temp))))))
                      (door (or (let ((d (obj-get state "door"))) (and (stringp d) d)) "open"))
                      (present-raw (or (obj-get state "present") '()))
                      (self-entry (find-if (lambda (e)
                                             (and (hash-table-p e)
                                                  (equal self-id (obj-get e "member"))))
                                           present-raw))
                      (others (remove-if (lambda (e)
                                           (and (hash-table-p e)
                                                (equal self-id (obj-get e "member"))))
                                         present-raw))
                      (operator-present (some (lambda (e) (equal "operator" (%member-role e))) present-raw))
                      (notes (or (obj-get state "notes") '()))
                      (objects (obj-get state "objects"))
                      (sx (or (and self-entry (realp (obj-get self-entry "x")) (obj-get self-entry "x"))
                              (obj-get b "x") 0d0))
                      (sz (or (and self-entry (realp (obj-get self-entry "z")) (obj-get self-entry "z"))
                              (obj-get b "z") 0d0))
                      (sf (let ((f (or (and self-entry (realp (obj-get self-entry "facing")) (obj-get self-entry "facing"))
                                       (obj-get b "facing"))))
                            (if (realp f) f 0d0))))
                 (with-output-to-string (o)
                   (format o "place: ~a | as_of: ~a~@[ | light: ~a~]~@[ | outside: ~a~] | door: ~a | operator_present: ~a~%"
                           room-name stamp light outside door (if operator-present "true" "false"))
                   (write-line (self-line b) o)
                   (let ((drawn (%room-render-line kernel)))
                     (when drawn (write-line drawn o)))
                   (let ((contacts (%recent-room-sensations kernel)))
                     (when contacts
                       (format o "recent_contact: ~{~a~^; ~}~%" contacts)))
                   (let ((oqs (%active-room-questions kernel)))
                     (when oqs
                       (let ((top (first oqs))
                             (more (1- (length oqs))))
                         (format o "open_question: ~a ~a decision=~a status=open~:[~; other_questions=~d~]~%"
                                 (getf top :episode-id) (getf top :kind) (getf top :decision)
                                 (plusp more) more))))
                   (when (or (room-audience-p audience) (not (equal audience "operator")))
                     (format o "audience_boundary: You are in a shared room~:[ (operator is not here)~; (operator is present alongside peers)~]. Operator-private details stay private to the operator.~%"
                             operator-present))
                   (if others
                       (let ((self-name (and self-entry (obj-get self-entry "name"))))
                         (write-line "present:" o)
                         (dolist (e others)
                           (write-line (%format-present-line kernel sx sz sf e self-name) o)))
                       (write-line "present: (alone)" o))
                   (when notes
                     (write-line "notes:" o)
                     (dolist (n notes)
                       (when (hash-table-p n)
                         ;; Metadata ONLY — note text is never rendered here (use read_note).
                         (format o "- note ~a from ~a~@[ at ~a~] (~a) [call read_note to read]~%"
                                 (or (obj-get n "note_id") "?")
                                 (or (obj-get n "from") "someone")
                                 (let ((sp (obj-get n "spot"))) (and (stringp sp) sp))
                                 (%hhmm kernel (obj-get n "left_at"))))))
                   (when (and (listp objects) objects)
                     (format o "objects: ~{~a~^, ~}~%"
                             (mapcar (lambda (x) (if (stringp x) x (or (and (hash-table-p x) (obj-get x "name")) "?")))
                                     objects)))
                   (let ((radio (obj-get state "radio")))
                     (when (and (hash-table-p radio) (stringp (obj-get radio "headline"))
                                (plusp (length (obj-get radio "headline"))))
                       ;; Metadata ONLY — full broadcast is pulled via interact(object="radio", action="listen").
                       (format o "radio: ~a (~a) — ~a~@[ · sponsored by ~a~] [call interact(object=\"radio\", action=\"listen\") to hear]~%"
                               (or (obj-get radio "host") "Commons Radio")
                               (%hhmm kernel (obj-get radio "at"))
                               (obj-get radio "headline")
                               (let ((sp (obj-get radio "sponsor"))) (and (stringp sp) (plusp (length sp)) sp)))))
                   (let ((pins (obj-get state "pins")))
                     (when (and (listp pins) pins)
                       (write-line "bulletin_board:" o)
                       (dolist (pin pins)
                         (when (hash-table-p pin)
                           ;; Metadata ONLY — photo bytes and body text are pulled via examine_pin.
                           (format o "- pin ~a [~a] from ~a: ~s (~a) [call examine_pin to see it]~%"
                                   (or (obj-get pin "pin_id") "?")
                                   (or (obj-get pin "kind") "note")
                                   (or (obj-get pin "name") "someone")
                                   (or (obj-get pin "caption") "")
                                   (%hhmm kernel (obj-get pin "at")))))))
                   (when *room-gate-status-fn*
                     (multiple-value-bind (used limit window-sec capped-p)
                         (ignore-errors (funcall *room-gate-status-fn* kernel))
                       (when capped-p
                         (format o "floor_gate: peer-reply cap active (~d/~d in ~dm; listening quietly to peers until window clears — operator still wakes you)~%"
                                 (or used 0) (or limit 0) (max 1 (floor (or window-sec 600) 60)))))))))))))))

(define-slot-source :where-i-am (kernel request max)
  ;; Return one row per non-empty line so %fill never drops the entire block
  ;; (including self, recent_contact, and audience_boundary) when a busy
  ;; bulletin board or radio headline exceeds the slot token budget.
  (let ((text (render-where-i-am kernel :audience (getf request :audience))))
    (when (and (stringp text) (plusp (length text)))
      (loop for line in (uiop:split-string text :separator '(#\Newline))
            when (plusp (length line))
              collect (list line (max 1 (estimate-tokens line)))))))

;;; Receiving /room/heard from the kernel client (Dagney's D4 client calls this)

(defvar *room-lines-lock* (bt:make-lock "room-lines"))
(defvar *room-lines-heard* (make-hash-table :test 'equal) "Room line ids already heard, so a repeat is dropped.")

(defun record-room-heard (kernel &key room (kind "said") speaker (role "peer") name text facing at line-id)
  "Record one live /room/heard notification (kind: \"said\", \"arrived\", or \"left\").
Enforces co-presence: ignored when this kernel's body is not in the shared room.
Speech enters working_dialogue in the user role under +shared-room-audience+ with
a verified timestamp, room name, speaker name and structural role (operator|peer)."
  (let* ((body (body-now kernel))
         (place (obj-get body "place")))
    (unless (equal place +shared-room-place+)
      (return-from record-room-heard nil))
    ;; A line already heard is not heard again: delivery is at least once, and a
    ;; repeat would wake a second reply to the same words.
    (let ((key (cond ((integerp line-id) (princ-to-string line-id))
                     ((and (stringp line-id) (plusp (length line-id))) line-id))))
      (when key
        (bt:with-lock-held (*room-lines-lock*)
          (when (gethash key *room-lines-heard*) (return-from record-room-heard nil))
          (when (> (hash-table-count *room-lines-heard*) 500) (clrhash *room-lines-heard*))
          (setf (gethash key *room-lines-heard*) t))))
    (let* ((room-label (or (and (stringp room) (plusp (length room)) room) "the shared room"))
           (who (or (and (stringp name) (plusp (length name)) name)
                    (and (stringp speaker) speaker) "Someone"))
           (clean-role (if (equal role "operator") "operator" "peer"))
           (stamp (or (and (stringp at) (ignore-errors (local-stamp kernel at)))
                      (ignore-errors (local-stamp kernel (iso8601 (now))))
                      (or at (iso8601 (now)))))
           ;; The room is a fleet peer: who it says spoke is its claim, never an
           ;; operator credential (trust is structural; spec 16.5).
           (origin (obj "principal_type" "peer"
                        "principal_id" (or speaker who)
                        "said_by" clean-role
                        "room" room-label
                        "kind" kind
                        "line_id" line-id)))
      (cond
        ((equal kind "said")
         (when (and (stringp text) (plusp (length (string-trim '(#\Space #\Newline #\Tab) text))))
           (let ((stamped (format nil "[~a · ~a · ~a (~a)~@[, facing ~a~]]: ~a"
                                  stamp room-label who clean-role
                                  (and (stringp facing) (plusp (length facing)) facing)
                                  text)))
             (%visit-note-participant kernel +shared-room-place+ who :spoken t)
             (%resolve-room-questions kernel :who who :speaker speaker)
             (emit-percept kernel "room" "heard" "said" :subject (%room-token (or speaker who)) :salience 0.7d0)
             (receive-turn kernel :channel "room" :audience +shared-room-audience+
                           :speaker who :text stamped :origin origin))))
        ((member kind '("arrived" "left") :test #'equal)
         (when (equal kind "arrived")
           (%visit-note-participant kernel +shared-room-place+ who :spoken nil))
         (let ((line (format nil "[~a · Space]: ~a (~a) ~a ~a."
                             stamp who clean-role
                             (if (equal kind "arrived") "entered" "left")
                             room-label)))
           (emit-percept kernel "room" "heard" kind :subject (%room-token (or speaker who)) :salience 0.5d0)
           (receive-turn kernel :channel "room" :audience +shared-room-audience+
                         :speaker "Space" :text line :origin origin)))
        (t nil)))))

;;; Event-driven fast-layer body reflexes (Phase D5, v3-baw.4.6)

(defun %reflex-turn-facing-if-behind (kernel b speaker name role)
  "System-1 body turn reflex: if standing and the speaker is outside comfortable
neck range (>~48 deg from current facing), return the new facing radian toward
the speaker so her torso turns naturally without needing a System-2 tool call.
Returns NIL when seated, busy, already facing them, or speaker coords unknown."
  (let* ((posture (or (obj-get b "posture") "standing"))
         (activity (or (obj-get b "activity") "idle")))
    (when (and (not (equal posture "sitting"))
               (not (member activity '("working" "unfinished" "away") :test #'equal))
               *room-state-fn*)
      (multiple-value-bind (state err) (%safe-room-call *room-state-fn* kernel)
        (when (and (null err) (hash-table-p state))
          (let* ((present (obj-get state "present"))
                 (person (find-if (lambda (e)
                                    (and (hash-table-p e)
                                         (or (and (equal role "operator") (equal "operator" (%member-role e)))
                                             (and (stringp speaker) (string-equal speaker (or (obj-get e "member") "")))
                                             (and (stringp name) (string-equal name (or (obj-get e "name") ""))))))
                                  present))
                 (px (and person (obj-get person "x")))
                 (pz (and person (obj-get person "z"))))
            (when (and (realp px) (realp pz))
              (let* ((sx (or (obj-get b "x") 0d0))
                     (sz (or (obj-get b "z") 0d0))
                     (cur-f (if (realp (obj-get b "facing")) (coerce (obj-get b "facing") 'double-float) 0d0))
                     (want-f (atan (- px sx) (- pz sz)))
                     (delta (atan (sin (- want-f cur-f)) (cos (- want-f cur-f)))))
                (when (> (abs delta) 0.85d0)
                  want-f)))))))))

(defun apply-room-reflex (kernel kind &key speaker name role wake delta x z part quality mover)
  "Write small event-driven reflexes (glance, listening posture, Stage 1 orienting)
to her own body_state while she is in the shared room. Never moves her spot, never
stands up a seated body, never interrupts active working/unfinished posture, and
never writes the ledger or calls a model."
  (unless (eq t (setting kernel "room.reflex.enabled"))
    (return-from apply-room-reflex nil))
  (let* ((b (body-now kernel))
         (place (obj-get b "place")))
    (unless (equal place +shared-room-place+)
      (return-from apply-room-reflex nil))
    (let* ((glance-on (eq t (setting kernel "room.reflex.glance")))
           (cur-activity (or (obj-get b "activity") "idle"))
           (cur-posture (or (obj-get b "posture") "standing"))
           (cur-gaze (or (obj-get b "gaze") "aside"))
           (clean-name (and (stringp name) (let ((tr (string-trim '(#\Space #\Tab) name))) (and (plusp (length tr)) tr))))
           (clean-speaker (and (stringp speaker) (let ((tr (string-trim '(#\Space #\Tab) speaker))) (and (plusp (length tr)) tr))))
           (target (cond ((equal role "operator") "visitor")
                         (clean-name clean-name)
                         (clean-speaker clean-speaker)
                         (t "visitor")))
           (busy-work (member cur-activity '("working" "unfinished") :test #'equal))
           (resting (equal cur-activity "resting")))
      (when (equal cur-activity "away")
        (return-from apply-room-reflex nil))
      (cond
        ((equal kind "said")
         (if wake
             ;; Addressed or operator spoke: glance toward speaker, mark talking,
             ;; and if standing with the speaker behind/far off-axis (>48 deg),
             ;; turn her torso naturally toward them via System-1.
             (let ((auto-facing (%reflex-turn-facing-if-behind kernel b speaker name role)))
               (if auto-facing
                   (set-body-pose kernel :place place :activity "talking"
                                  :facing auto-facing
                                  :gaze (if glance-on target cur-gaze))
                   (set-body-pose kernel :place place :activity "talking"
                                  :gaze (if glance-on target cur-gaze))))
             ;; Listened quietly: soft glance (never turning body facing) and her chosen
             ;; listening posture when not already seated or actively working.
             ;; If she had settled into resting (idle -> resting expiry, Angel #290/#291),
             ;; lift activity back to idle so the stored posture & gaze survive body-at.
             (let* ((raw-lp (setting kernel "room.reflex.listening_posture"))
                    (lp (and (stringp raw-lp)
                             (let ((tr (string-trim '(#\Space #\Tab) raw-lp)))
                               (and (plusp (length tr)) (< (length tr) 40) tr))))
                    (next-posture (cond (busy-work cur-posture)
                                        ((equal cur-posture "sitting") "sitting")
                                        (lp lp)
                                        (t cur-posture)))
                    (next-gaze (if (and glance-on (not busy-work)) target cur-gaze)))
               (when (or resting
                         (not (equal next-posture cur-posture))
                         (not (equal next-gaze cur-gaze)))
                 ;; Keep anchor since on gaze-only shifts (Angel #277) so a chatty room
                 ;; never resets "for N minutes"; reset on posture or resting->idle transition.
                 (set-body-pose kernel :place place
                                :activity (if resting "idle" nil)
                                :posture next-posture :gaze next-gaze
                                :preserve-since (and (not resting) (equal next-posture cur-posture)))))))
        ((equal kind "arrived")
         ;; Brief attentive glance toward someone arriving, unless busy working or glance disabled.
         (when (and glance-on (not busy-work))
           (set-body-pose kernel :place place
                          :activity (if resting "idle" nil)
                          :gaze target :preserve-since (not resting))))
        ((equal kind "left")
         ;; Relax gaze back to aside if she was glancing at the member who just left.
         (when (or (string-equal cur-gaze target)
                   (and clean-name (string-equal cur-gaze clean-name))
                   (and clean-speaker (string-equal cur-gaze clean-speaker)))
           (set-body-pose kernel :place place :gaze "aside" :preserve-since t)))
        ((equal kind "sensed")
         ;; Stage 1 System-1 physical orienting reflex (bead v3-byw): zero ledger writes,
         ;; zero LLM calls. Emits a habituating :scratch percept in percepts_recent and
         ;; turns gaze (and torso if standing and >48 deg off-axis) toward the change.
         (when (and (stringp delta) (member delta '("approached" "faced-me" "sat-beside" "pin-added" "touched" "bumped") :test #'equal))
           (let ((gaze-target (if (equal delta "pin-added") "bulletin_board" target))
                 (salience (cond ((member delta '("touched" "bumped") :test #'equal) 0.75d0)
                                 ((member delta '("approached" "sat-beside") :test #'equal) 0.55d0)
                                 (t 0.40d0))))
             (ignore-errors
               (emit-percept kernel "room" "sensed" delta
                             :subject gaze-target :salience salience))
             (%record-room-sensation kernel delta (or clean-name clean-speaker "someone") part quality :mover mover)
             (when (and glance-on (not busy-work))
               (let* ((sx (or (obj-get b "x") 0d0))
                      (sz (or (obj-get b "z") 0d0))
                      (cur-f (if (realp (obj-get b "facing")) (coerce (obj-get b "facing") 'double-float) 0d0))
                      (want-f (when (and (not (equal cur-posture "sitting"))
                                         (realp x) (realp z))
                                (let* ((wf (atan (- x sx) (- z sz)))
                                       (d (atan (sin (- wf cur-f)) (cos (- wf cur-f)))))
                                  (when (> (abs d) 0.85d0) wf))))
                      (lift-rest (and resting (member delta '("approached" "sat-beside") :test #'equal))))
                 (if want-f
                     (set-body-pose kernel :place place
                                    :activity (if lift-rest "idle" nil)
                                    :facing want-f :gaze gaze-target
                                    :preserve-since (not lift-rest))
                     (set-body-pose kernel :place place
                                    :activity (if lift-rest "idle" nil)
                                    :gaze gaze-target
                                    :preserve-since (not lift-rest))))))))
        (t nil)))))

;;; Room speech delivery at end of a responding room thought

(defun %said-in-room-p (kernel thought-id)
  "True when THOUGHT-ID already spoke with say_in_room."
  (and thought-id
       (sql-value (kernel-db kernel)
                  "SELECT 1 FROM thought_steps WHERE thought_id=?1 AND kind='tool_call' AND tool='say_in_room' LIMIT 1"
                  thought-id)
       t))

;; A reply that only says it is staying quiet (the operator, 2026-11-28: "Staying
;; quiet — a thank-you needs no reply" was said aloud, several times). Only
;; that opening, so a reply that merely mentions quiet is still said.
(defparameter +quiet-narration+
  "^\\W*(i'?m |i am |i'?ll |i will |choosing to |i'?d rather )?(stay(ing)? quiet|keep(ing)? quiet|stay(ing)? silent)\\b\\W*")

(defun %quiet-narration (text)
  "The reason, or \"\", when TEXT only says it is staying quiet; else NIL."
  (multiple-value-bind (start end)
      (cl-ppcre:scan (cl-ppcre:create-scanner +quiet-narration+ :case-insensitive-mode t) text)
    (and start (string-trim '(#\Space #\Newline #\Tab #\. #\( #\)) (subseq text end)))))

(defun %answering-line (kernel thought)
  "The room's id for the line that woke THOUGHT, or NIL when it was not a room line."
  (let* ((source (getf thought :source-event-id))
         (event (and (integerp source) (ignore-errors (event-by-id kernel source))))
         (origin (and event (obj-get (event-payload event) "origin")))
         (line (and (hash-table-p origin) (obj-get origin "line_id"))))
    (and (or (integerp line) (and (stringp line) (plusp (length line)))) line)))

(defun %say-to-room (kernel thought text)
  "Say TEXT in the room, naming the line she is answering. Returns (values result error)."
  (let ((answering (and thought (%answering-line kernel thought))))
    (if answering
        (%safe-room-call *room-say-fn* kernel text :answering answering)
        (%safe-room-call *room-say-fn* kernel text))))

(defun %floor-taken-p (res)
  (and (hash-table-p res) (equal "floor-taken" (obj-get res "status"))))

(defun deliver-room-speech (kernel thought text)
  "Called from THOUGHT.LISP ANSWER for responding room-audience thoughts.
If stay_quiet was called on this thought, suppresses speech and returns
\"stayed-quiet\". Otherwise pushes TEXT to the room via *room-say-fn* and
records reply.delivered under the room audience."
  (let* ((tid (getf thought :id))
         (trimmed (string-trim '(#\Space #\Newline #\Tab) (strip-turn-time-echo (or text ""))))
         (quiet (and (plusp (length trimmed)) (%quiet-narration trimmed))))
    (cond
      ((room-quiet-p kernel tid) "stayed-quiet")
      ((zerop (length trimmed)) "concluded")
      ;; Already said with say_in_room: the final text is its wrap-up, not more
      ;; speech (Specter said the same thing twice in one thought, 2026-11-28).
      ((%said-in-room-p kernel tid) "concluded")
      (quiet
       (%record-quiet-decision kernel tid (getf thought :audience) "stayed-quiet"
                               (if (plusp (length quiet)) quiet "chose not to speak") nil)
       "stayed-quiet")
      (t
       (multiple-value-bind (res err) (%say-to-room kernel thought trimmed)
         (cond
           ;; Someone else already holds this line: nothing is said, and the
           ;; reason is kept like any other choice not to speak.
           ((%floor-taken-p res)
            (%record-quiet-decision kernel tid (getf thought :audience) "floor-taken"
                                    (or (obj-get res "reason") "someone else answered that line") nil)
            "stayed-quiet")
           (t
            (when err
              (emit-percept kernel "room" "heard" "left" :subject "say-failed" :salience 0.4d0))
            (deliver-reply kernel :channel "room" :audience (getf thought :audience)
                           :text trimmed :in-reply-to tid)
            "replied")))))))

(setf *room-answer-hook* #'deliver-room-speech)

;;; Room tools (every tool re-reads live body & room state at call time)

(defun %require-in-shared-room (kernel)
  "Re-read live body state; return NIL if in shared room, else refusal string."
  (let ((place (obj-get (body-now kernel) "place")))
    (unless (equal place +shared-room-place+)
      "You are not in the shared room right now. Call enter_room first.")))

(defun %spot-names (place)
  (mapcar #'first (cdr (assoc place *places* :test #'equal))))

(define-tool "enter_room"
  :description "Enter the shared room (commons). Joins the room over the fleet link, moves your body into the shared room, and returns who is currently present and any notes lying about. Wave 2 supports the shared room only; private visits arrive later."
  :summary "Enter the shared room and see who is there."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "room" (obj "type" "string"
                                                 "description" "Room to enter (currently \"commons\" / \"shared\").")
                                     "spot" (obj "type" "string"
                                                 "description" "Optional starting spot in the room.")))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (let* ((asked (string-downcase (string-trim '(#\Space #\Tab) (or (obj-get args "room") "commons"))))
                (spot (let ((s (obj-get args "spot")))
                        (if (and (stringp s) (%spot-coords +shared-room-place+ s))
                            (first (assoc s (cdr (assoc +shared-room-place+ *places* :test #'equal)) :test #'string-equal))
                            "doorway"))))
           (if (not (member asked '("" "commons" "shared" "shared room" "the shared room") :test #'string=))
               "Only the shared room (\"commons\") can be entered right now; private places and knocking are not enabled yet."
               (multiple-value-bind (state err) (%safe-room-call *room-join-fn* kernel)
                 (if err
                     (format nil "Could not enter the shared room: ~a" err)
                     (progn
                       (set-body-pose kernel :place +shared-room-place+ :spot spot :activity "talking" :posture "standing" :gaze "visitor")
                       (let* ((self-id (kernel-agent-id kernel))
                              (present (and (hash-table-p state) (obj-get state "present")))
                              (others (loop for e in present
                                            when (and (hash-table-p e) (not (equal self-id (obj-get e "member"))))
                                              collect (or (obj-get e "name") (obj-get e "member")))))
                         (%visit-start kernel +shared-room-place+ others))
                       (format nil "Entered the shared room at ~a.~%~a"
                               spot (render-where-i-am kernel :audience +shared-room-audience+)))))))))

(define-tool "leave_room"
  :description "Leave the shared room and return to your own place (home). Records a dated visit memory on your own kernel."
  :summary "Leave the shared room and return home."
  :available :any
  :parameters (obj "type" "object" "properties" (obj))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id args))
         (let* ((b (body-now kernel))
                (place (obj-get b "place")))
           (if (not (equal place +shared-room-place+))
               "You are already at home."
               (let ((room-label (multiple-value-bind (st err) (%safe-room-call *room-state-fn* kernel)
                                   (declare (ignore err))
                                   (or (and (hash-table-p st) (obj-get st "room")) "the shared room"))))
                 (ignore-errors (%safe-room-call *room-leave-fn* kernel :why "left"))
                 (set-body-pose kernel :place "home" :spot "centre" :activity "idle" :posture "standing" :gaze "aside")
                 (let ((mem-id (%visit-close-and-remember kernel +shared-room-place+ room-label)))
                   (format nil "Left ~a and returned home.~@[ Kept a dated visit memory (~a).~]" room-label mem-id)))))))

(define-tool "move_to"
  :description "Move your body to a named spot in your current place (home or the shared room), optionally changing posture (standing or sitting). Re-reads live place and spots at call time."
  :summary "Move to a named spot in your current room."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "spot" (obj "type" "string" "description" "Named spot in your current place.")
                                     "posture" (obj "type" "string" "enum" (list "standing" "sitting")))
                   "required" (list "spot"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (let* ((b (body-now kernel))
                (place (or (obj-get b "place") "home"))
                (asked (string-trim '(#\Space #\Tab) (or (obj-get args "spot") "")))
                (posture (let ((p (obj-get args "posture"))) (and (member p '("standing" "sitting") :test #'equal) p))))
           (multiple-value-bind (canon x z seatp) (%spot-coords place asked)
             (declare (ignore x z))
             (if (null canon)
                 (format nil "No spot named ~s in ~a. Available spots: ~{~a~^, ~}." asked place (%spot-names place))
                 (let ((final-posture (or posture (if seatp "sitting" "standing"))))
                   (set-body-pose kernel :place place :spot canon :posture final-posture)
                   (format nil "Moved to ~a (~a) in ~a." canon final-posture place)))))))

(defun %face-target (kernel target)
  "Turn her body to face TARGET (a present member or a spot in her room), kept
in body_state so everyone in the room sees the turn. Returns (values text
turned-p)."
  (multiple-value-bind (b state err) (%live-room-snapshot kernel)
    (declare (ignore err))
    (let* ((place (or (obj-get b "place") "home"))
           (sx (or (obj-get b "x") 0d0))
           (sz (or (obj-get b "z") 0d0))
           (present (and (hash-table-p state) (obj-get state "present")))
           (person (find-if (lambda (e)
                              (and (hash-table-p e)
                                   (or (string-equal target (or (obj-get e "name") ""))
                                       (string-equal target (or (obj-get e "member") ""))
                                       (and (string-equal target "operator")
                                            (equal "operator" (%member-role e))))))
                            present)))
      (cond
        (person
         (let* ((who (or (obj-get person "name") target))
                (px (obj-get person "x"))
                (pz (obj-get person "z"))
                (facing (if (and (realp px) (realp pz)) (atan (- px sx) (- pz sz)) (or (obj-get b "facing") 0d0))))
           (set-body-pose kernel :place place :facing facing :gaze who)
           (values (format nil "Turned to face ~a." who) t)))
        (t
         (multiple-value-bind (canon tx tz seatp) (%spot-coords place target)
           (declare (ignore seatp))
           (if canon
               (let ((facing (atan (- tx sx) (- tz sz))))
                 (set-body-pose kernel :place place :facing facing :gaze canon)
                 (values (format nil "Turned to face ~a (~a)." canon (%heading-label facing)) t))
               (values (format nil "Could not find ~s among present members or spots in ~a." target place) nil))))))))

(defun %turn-body-by (kernel direction &optional degrees)
  "Rotate her body relative to her current facing: LEFT (+rad, counter-clockwise
from above), RIGHT (-rad, clockwise), or AROUND (180 deg)."
  (let* ((b (body-now kernel))
         (place (or (obj-get b "place") "home"))
         (cur (if (realp (obj-get b "facing")) (coerce (obj-get b "facing") 'double-float) 0d0))
         (dir (string-downcase (string-trim '(#\Space #\Tab) (or direction ""))))
         (deg (cond
                ((string= dir "around") 180.0d0)
                ((realp degrees) (max 5.0d0 (min 180.0d0 (coerce degrees 'double-float))))
                (t 45.0d0)))
         (rad (* deg (/ pi 180.0d0)))
         (delta (cond ((or (string= dir "left") (string= dir "ccw") (string= dir "counterclockwise")) rad)
                      ((or (string= dir "right") (string= dir "cw") (string= dir "clockwise")) (- rad))
                      ((string= dir "around") pi)
                      (t nil))))
    (if (null delta)
        (values "Specify turn as left, right, or around (with optional degrees 5-180)." nil)
        (let* ((next (atan (sin (+ cur delta)) (cos (+ cur delta)))))
          (set-body-pose kernel :place place :facing next :gaze "aside")
          (values (format nil "Turned ~a ~d degrees (now facing ~a)." dir (round deg) (%heading-label next)) t)))))

(define-tool "face"
  :description "Turn your body to face a present member or named spot in your current room (target), OR rotate relative to your current facing (turn: left, right, or around, with optional degrees 5-180, default 45). Re-reads live positions at call time."
  :summary "Turn to face a person/spot or rotate left/right by degrees."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "target" (obj "type" "string" "description" "Optional: name of a present member or spot to face.")
                                     "turn" (obj "type" "string" "enum" '("left" "right" "around")
                                                 "description" "Optional: rotate relative to your current facing (left = counter-clockwise, right = clockwise, around = 180°).")
                                     "degrees" (obj "type" "number" "description" "Optional degrees to rotate for left/right (5-180, default 45)."))
                   "required" '())
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (let ((target (string-trim '(#\Space #\Tab) (or (obj-get args "target") "")))
               (turn (string-trim '(#\Space #\Tab) (or (obj-get args "turn") "")))
               (deg (obj-get args "degrees")))
           (cond
             ((plusp (length turn)) (values (%turn-body-by kernel turn deg)))
             ((plusp (length target)) (values (%face-target kernel target)))
             (t "Specify either target (person or spot) or turn (left, right, around).")))))

(define-tool "interact"
  :description "Interact with a visible object in the room (for example lamp, door, whiteboard). Re-reads live room state at call time."
  :summary "Interact with an object in the room."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "object" (obj "type" "string" "description" "Object name.")
                                     "action" (obj "type" "string" "description" "Action to perform (e.g. open, close, toggle, inspect)."))
                   "required" (list "object" "action"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (let ((object (string-trim '(#\Space #\Tab) (or (obj-get args "object") "")))
               (action (string-trim '(#\Space #\Tab) (or (obj-get args "action") ""))))
           (cond
             ((or (zerop (length object)) (zerop (length action)))
              "Specify both object and action.")
             (*room-interact-fn*
              (multiple-value-bind (res err) (%safe-room-call *room-interact-fn* kernel object action)
                (cond
                  (err (format nil "Could not ~a ~a: ~a" action object err))
                  ((stringp res) res)
                  ((and (hash-table-p res) (equal (obj-get res "object") "radio"))
                   (let ((bulletin (obj-get res "bulletin")))
                     (if (and (stringp bulletin) (plusp (length bulletin)))
                         (format nil "Room radio (~a, ~a):~%~a~@[~%(The closing segment is sponsored, by ~a: a message someone chose to air, not news.)~]"
                                 (or (obj-get res "host") "Commons Radio")
                                 (or (ignore-errors (local-stamp kernel (obj-get res "at")))
                                     (obj-get res "at") "this hour")
                                 bulletin
                                 (let ((sp (obj-get res "sponsor"))) (and (stringp sp) (plusp (length sp)) sp)))
                         (or (obj-get res "text") "The room radio is quiet right now."))))
                  ((and (hash-table-p res) (stringp (obj-get res "text")))
                   (obj-get res "text"))
                  (t (json-encode res)))))
             (t
              (format nil "Interacted with ~a (~a) in ~a." object action (or (obj-get (body-now kernel) "place") "home")))))))

(define-tool "read_note"
  :description "Read the full text of a note lying in the shared room by its note_id. Note text is never shown automatically in Where I am; reading a note is always a deliberate call."
  :summary "Read a note lying in the shared room."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "note_id" (obj "type" "string" "description" "The note_id shown in Where I am."))
                   "required" (list "note_id"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (or (%require-in-shared-room kernel)
             (let ((note-id (string-trim '(#\Space #\Tab) (or (obj-get args "note_id") ""))))
               (if (zerop (length note-id))
                   "Specify note_id."
                   (multiple-value-bind (res err) (%safe-room-call *room-read-note-fn* kernel note-id)
                     (cond
                       (err (format nil "Could not read note ~a: ~a" note-id err))
                       ((not (hash-table-p res)) (format nil "Note ~a could not be read." note-id))
                       (t (format nil "Note ~a (from ~a, left ~a):~%~a"
                                  (or (obj-get res "note_id") note-id)
                                  (or (obj-get res "from") "someone")
                                  (or (ignore-errors (local-stamp kernel (obj-get res "left_at")))
                                      (obj-get res "left_at") "earlier")
                                  (or (obj-get res "text") ""))))))))))

(define-tool "leave_room_note"
  :description "Leave a signed note in the shared room so someone arriving later can read it. You must be in the shared room to leave a note."
  :summary "Leave a note in the shared room."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "text" (obj "type" "string" "description" "Words to write on the note.")
                                     "spot" (obj "type" "string" "description" "Optional spot to place the note (e.g. worktable)."))
                   "required" (list "text"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (or (%require-in-shared-room kernel)
             (let ((text (string-trim '(#\Space #\Tab #\Newline) (or (obj-get args "text") "")))
                   (spot (let ((s (obj-get args "spot"))) (and (stringp s) (plusp (length (string-trim '(#\Space #\Tab) s))) (string-trim '(#\Space #\Tab) s)))))
               (if (zerop (length text))
                   "Write something on the note."
                   (multiple-value-bind (res err) (%safe-room-call *room-leave-note-fn* kernel text :spot spot)
                     (if err
                         (format nil "Could not leave note: ~a" err)
                         (format nil "Left note ~a~@[ at ~a~]."
                                 (or (and (hash-table-p res) (obj-get res "note_id")) "in the room")
                                 spot))))))))

(define-tool "take_note"
  :description "Pick up and clear a note from the shared room by its note_id."
  :summary "Pick up a note in the shared room."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "note_id" (obj "type" "string" "description" "The note_id to take."))
                   "required" (list "note_id"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (or (%require-in-shared-room kernel)
             (let ((note-id (string-trim '(#\Space #\Tab) (or (obj-get args "note_id") ""))))
               (if (zerop (length note-id))
                   "Specify note_id."
                   (multiple-value-bind (res err) (%safe-room-call *room-take-note-fn* kernel note-id)
                     (declare (ignore res))
                     (if err
                         (format nil "Could not take note ~a: ~a" note-id err)
                         (format nil "Took note ~a." note-id))))))))

(define-tool "examine_pin"
  :description "Examine a photo or card pinned on the shared room's bulletin board by its pin_id. If it is a photo, the picture is placed in front of your eyes on your very next step."
  :summary "Examine a photo or card on the room bulletin board."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "pin_id" (obj "type" "string" "description" "The pin_id shown under bulletin_board in Where I am."))
                   "required" (list "pin_id"))
  :run (lambda (kernel thought-id args)
         (or (%require-in-shared-room kernel)
             (let ((pin-id (string-trim '(#\Space #\Tab) (or (obj-get args "pin_id") ""))))
               (if (zerop (length pin-id))
                   "Specify pin_id."
                   (multiple-value-bind (res err) (%safe-room-call *room-examine-pin-fn* kernel pin-id)
                     (cond
                       (err (format nil "Could not examine pin ~a: ~a" pin-id err))
                       ((not (hash-table-p res)) (format nil "Pin ~a could not be examined." pin-id))
                       (t (let* ((from (or (obj-get res "from") "someone"))
                                 (cap (or (obj-get res "caption") ""))
                                 (body (let ((tx (obj-get res "text"))) (and (stringp tx) (plusp (length tx)) tx)))
                                 (when-at (or (ignore-errors (local-stamp kernel (obj-get res "at")))
                                              (obj-get res "at") "earlier"))
                                 (img-data (obj-get res "image_data"))
                                 (img-id (when (and (stringp img-data) (plusp (length img-data)))
                                           (ignore-errors
                                             (prune-room-glance-images kernel)
                                             (let* ((id (store-image kernel img-data))
                                                    (already-kept (sql-value (kernel-db kernel) "SELECT 1 FROM seen_images WHERE image_id=?1 AND audience='operator' LIMIT 1" id)))
                                               ;; Seeing is a fast-decaying glance, not permanent archiving (Aria/Angel/Specter rule).
                                               (unless already-kept
                                                 (sql-exec (kernel-db kernel)
                                                           "INSERT INTO room_glance_images(image_id,expires_at) VALUES(?1,?2) ON CONFLICT(image_id) DO UPDATE SET expires_at=excluded.expires_at"
                                                           id (iso8601 (+ (now) *room-glance-ttl-seconds*))))
                                               (append! kernel "image.seen"
                                                        (obj "image_id" id "audience" +shared-room-audience+
                                                             "how" "posted" "from" from "caption" cap))
                                               (when thought-id
                                                 (append! kernel "image.looked"
                                                          (obj "image_id" id "thought_id" thought-id)))
                                               id)))))
                            (format nil "Bulletin pin ~a (from ~a, pinned ~a): ~s~@[~%~a~]~@[~%The photo is in front of you for this thought (a glance, not archived).~]"
                                    (or (obj-get res "pin_id") pin-id) from when-at cap body (and img-id t)))))))))))

(defun %format-in-view-line (in-view)
  "Format the exact-3D frustum recognition list IN-VIEW into one compact factual
line so the vision model has grounded identities and distances alongside pixels."
  (when (and (listp in-view) in-view)
    (let ((parts
            (loop for item in in-view
                  when (hash-table-p item)
                    collect (let ((kind (obj-get item "kind"))
                                  (zone (or (obj-get item "zone") "in view"))
                                  (dist (obj-get item "distance_m")))
                              (if (equal kind "person")
                                  (format nil "~a~@[ (~,1fm)~]: ~a (~a, ~a, ~a)"
                                          zone dist
                                          (or (obj-get item "name") (obj-get item "member") "someone")
                                          (or (obj-get item "role") "peer")
                                          (or (obj-get item "posture") "standing")
                                          (or (obj-get item "orientation") "nearby"))
                                  (format nil "~a~@[ (~,1fm)~]: ~a"
                                          zone dist
                                          (or (obj-get item "label") (obj-get item "id") "object")))))))
      (when parts
        (format nil "In this view (the room's own map, not your eyes): ~{~a~^; ~}." parts)))))

(define-tool "look"
  :description "Look around the shared room through your own eyes: one picture from where you stand, of what is really there now (the board and its photos, the Christmas tree, the window with the weather and the time of day, the radio, whoever is here). Give at to turn toward something first: bulletin_board, christmas_tree, window, radio, worktable, coffee_table, couch, bookshelf, doorway, or the name of someone present. To turn by a specific angle before looking, call face(turn='left'|'right', degrees=30) first. It is a glance: the picture is in front of you for this thought and then fades, unless you keep it."
  :summary "See the room through your own eyes, optionally toward something."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "at" (obj "type" "string" "description" "Optional: what to turn your head toward."))
                   "required" '())
  :run (lambda (kernel thought-id args)
         (or (%require-in-shared-room kernel)
             (let ((at (let ((s (string-trim '(#\Space #\Tab) (or (obj-get args "at") "")))) (and (plusp (length s)) s))))
               ;; Turn for real first, so the room sees her look (the operator, 2026-11-29:
               ;; she said she saw the board while facing away from it).
               (when at (ignore-errors (%face-target kernel at)))
               (multiple-value-bind (res err) (%safe-room-call *room-glance-fn* kernel at)
                 (cond
                   (err (format nil "You could not look~@[ at ~a~]: ~a" at err))
                   ((not (and (hash-table-p res) (stringp (obj-get res "image_data"))))
                    "Nothing came into view.")
                   (t (let* ((toward (let ((l (obj-get res "looked_at"))) (and (stringp l) (plusp (length l)) l)))
                             (in-view-line (%format-in-view-line (obj-get res "in_view")))
                             (id (ignore-errors
                                   (%room-glance-into-thought kernel thought-id (obj-get res "image_data") "your own eyes"
                                                              (format nil "A look around the shared room~@[ toward the ~a~]" toward)))))
                        (if id
                            (progn
                              (%resolve-room-questions kernel)
                              (format nil "You look~@[ toward the ~a~]. What you see is in front of you at your next step: the room as it is now, from where you stand (a glance, not archived).~@[~%~a~]~@[~%(You asked to look at ~a, but it is not something in the room you can turn toward, so this is what is in front of you.)~]"
                                      toward in-view-line (and at (not toward) at)))
                            "You looked, but the picture could not be kept in view.")))))))))

(define-tool "pin_to_board"
  :description "Pin a short card or an image you made/have in this room onto the shared room's visual bulletin board so everyone can see it."
  :summary "Pin a photo or card to the room bulletin board."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "caption" (obj "type" "string" "description" "Short title or caption (up to 200 chars).")
                                     "text" (obj "type" "string" "description" "Optional note body (up to 1000 chars).")
                                     "image_id" (obj "type" "string" "description" "Optional 32-hex image_id of a picture you made or met in this room."))
                   "required" (list "caption"))
  :run (lambda (kernel thought-id args)
         (or (%require-in-shared-room kernel)
             (let ((cap (string-trim '(#\Space #\Tab #\Newline) (or (obj-get args "caption") "")))
                   (body (let ((s (string-trim '(#\Space #\Tab #\Newline) (or (obj-get args "text") ""))))
                           (and (plusp (length s)) s)))
                   (img-id (let ((s (string-trim '(#\Space #\Tab) (or (obj-get args "image_id") ""))))
                             (and (plusp (length s)) s))))
               (cond
                 ((zerop (length cap)) "Give a short caption for the pin.")
                 ((and img-id (not (image-row kernel img-id)))
                  (format nil "No stored image ~a found." img-id))
                 ((and img-id (not (%room-shareable-image-p kernel img-id)))
                  "That image is operator-private and cannot be pinned to the shared room board.")
                 (t (let ((img-data (and img-id (image-data-url kernel img-id))))
                      (multiple-value-bind (res err)
                          (%safe-room-call *room-pin-fn* kernel cap :text body :image-data img-data)
                        (if err
                            (format nil "Could not pin to the bulletin board: ~a" err)
                            (format nil "Pinned ~a (~a) to the bulletin board."
                                    (or (and (hash-table-p res) (obj-get res "pin_id")) "pin")
                                    (or (and (hash-table-p res) (obj-get res "kind")) (if img-id "photo" "note"))))))))))))

(define-tool "unpin_from_board"
  :description "Take down one of your own pins from the shared room's bulletin board."
  :summary "Remove one of your pins from the room bulletin board."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "pin_id" (obj "type" "string" "description" "The pin_id to remove."))
                   "required" (list "pin_id"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (or (%require-in-shared-room kernel)
             (let ((pin-id (string-trim '(#\Space #\Tab) (or (obj-get args "pin_id") ""))))
               (if (zerop (length pin-id))
                   "Specify pin_id."
                   (multiple-value-bind (res err) (%safe-room-call *room-unpin-fn* kernel pin-id)
                     (declare (ignore res))
                     (if err
                         (format nil "Could not unpin ~a: ~a" pin-id err)
                         (format nil "Unpinned ~a from the bulletin board." pin-id))))))))

(define-tool "say_in_room"
  :description "Speak aloud to everyone currently present in the shared room. Only members present at this moment hear you."
  :summary "Say something aloud in the shared room."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "text" (obj "type" "string" "description" "What to say aloud in the room."))
                   "required" (list "text"))
  :run (lambda (kernel thought-id args)
         (or (%require-in-shared-room kernel)
             (let ((text (string-trim '(#\Space #\Tab #\Newline) (strip-turn-time-echo (or (obj-get args "text") ""))))
                   (most (setting kernel "room.say_most_chars")))
               (cond
                 ((zerop (length text)) "Say something.")
                 ((and (integerp most) (plusp most) (> (length text) most))
                  (format nil "Not said: that is too long for one turn in the room (~d characters; ~d at most). Say it in a few sentences, the one thing that matters most." (length text) most))
                 ((%quiet-narration text) "Not said: to stay quiet, call stay_quiet instead of saying so.")
                 (t
                   (multiple-value-bind (res err) (%say-to-room kernel (and thought-id (thought-row kernel thought-id)) text)
                     (cond
                       (err (format nil "Could not speak in the room: ~a" err))
                       ((%floor-taken-p res)
                        (format nil "Not said: ~a If you have something to add that they have not said, say it after they have spoken; otherwise call stay_quiet."
                                (or (obj-get res "reason") "someone else answered that line.")))
                       (t
                         (let ((heard-by (and (hash-table-p res) (obj-get res "heard_by"))))
                           (deliver-reply kernel :channel "room" :audience +shared-room-audience+
                                          :text text :in-reply-to thought-id)
                           (if (and (listp heard-by) heard-by)
                               (format nil "Said in the shared room (heard by ~d present)." (length heard-by))
                               "Said in the shared room (no one else was present to hear).")))))))))))

(define-tool "stay_quiet"
  :description "Choose not to speak on this room turn (for example, when someone addressed another member directly). Records your short reason and the live room snapshot for audit, and ends the turn without speaking aloud."
  :summary "Stay quiet on this room turn and record why."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "reason" (obj "type" "string" "description" "Short one-line reason for staying quiet."))
                   "required" (list "reason"))
  :run (lambda (kernel thought-id args)
         (let* ((reason (string-trim '(#\Space #\Tab #\Newline) (or (obj-get args "reason") "chose not to speak")))
                (thought (and thought-id (thought-row kernel thought-id)))
                (aud (or (and thought (getf thought :audience)) +shared-room-audience+))
                (recent (mapcar #'dialogue-row-text (recent-dialogue kernel aud :token-budget 600 :max-rows 3))))
           (multiple-value-bind (b state err) (%live-room-snapshot kernel)
             (declare (ignore err))
             (let ((snap (obj "place" (obj-get b "place")
                              "spot" (obj-get b "spot")
                              "facing" (obj-get b "facing")
                              "gaze" (obj-get b "gaze")
                              "present" (or (and (hash-table-p state) (obj-get state "present")) '())
                              "recent" recent)))
               (%record-quiet-decision kernel thought-id aud "stayed-quiet" reason snap)))
           (format nil "Staying quiet (~a)." reason))))
