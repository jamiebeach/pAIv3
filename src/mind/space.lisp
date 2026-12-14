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

(defvar *room-self-id-fn* nil
  "(lambda (kernel)) -> her fleet/room member id (bound by src/api/room-client.lisp).")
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
(defvar *room-plugin-fn* nil
  "(lambda (kernel plugin subpath args)) -> the room plugin's answer object, or signals its refusal.")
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
  "Return (values canon x z seatp default-facing) for SPOT-NAME in PLACE."
  (let ((s (and spot-name (assoc spot-name (cdr (assoc place *places* :test #'equal)) :test #'string-equal))))
    (when s
      (let ((f (member :facing s)))
        (values (first s) (second s) (third s) (and (member :seat s) t)
                (and (second f) (float (second f) 1d0)))))))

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
      (when (stringp spot) (format o " near=~a" spot))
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

;;; Room-sensation episode ring & scratch open-question helpers live in
;;; src/mind/situation.lisp (migrated for one-loop stage 2).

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

(defun %room-self-id (kernel)
  "Her member id in the shared room (fleet-agent-id when paired, else kernel-agent-id)."
  (or (and *room-self-id-fn* (ignore-errors (funcall *room-self-id-fn* kernel)))
      (kernel-agent-id kernel)))

(defun %self-member-p (kernel state entry)
  "True when room present ENTRY refers to this agent (matching room-state's
authoritative \"self\", her fleet-agent-id, or her kernel-agent-id)."
  (when (hash-table-p entry)
    (let ((m (obj-get entry "member"))
          (s (and (hash-table-p state) (obj-get state "self")))
          (fid (%room-self-id kernel))
          (kid (kernel-agent-id kernel)))
      (and (stringp m)
           (or (and (stringp s) (equal m s))
               (and (stringp fid) (equal m fid))
               (and (stringp kid) (equal m kid)))))))

(defun render-where-i-am (kernel &key audience)
  "Compact #02 structured 'Where I am' block with as_of stamp.
At home: shows her own home pose (private-filtered when AUDIENCE is not operator).
In the shared room: reads live room state; if unreachable or membership lapsed,
resets her own body back to home cleanly (failure invariant)."
  (let* ((now-iso (iso8601 (now)))
         (stamp (or (ignore-errors (local-stamp kernel now-iso)) now-iso))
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
                      (self-entry (find-if (lambda (e) (%self-member-p kernel state e))
                                           present-raw))
                      (others (remove-if (lambda (e) (%self-member-p kernel state e))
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
                   ;; Semantic spatial map (v3-u6g): record static room object
                   ;; geometry (throttled), then render ego-centric facing_view
                   ;; (landmarks + present people + pose provenance) and dated
                   ;; dynamic memory markers.
                   (when (listp objects)
                     (dolist (obj-item objects)
                       (let* ((oid (cond ((stringp obj-item) obj-item)
                                         ((hash-table-p obj-item) (or (obj-get obj-item "id") (obj-get obj-item "name")))))
                              (lbl (cond ((stringp obj-item) obj-item)
                                         ((hash-table-p obj-item) (or (obj-get obj-item "label") (obj-get obj-item "name") oid))))
                              (kind (or (and (hash-table-p obj-item) (obj-get obj-item "kind")) "furniture"))
                              (raw-x (and (hash-table-p obj-item) (obj-get obj-item "x")))
                              (raw-z (and (hash-table-p obj-item) (obj-get obj-item "z"))))
                         (when (and (stringp oid) (plusp (length oid)))
                           (multiple-value-bind (canon sx-o sz-o seatp)
                               (if (and (realp raw-x) (realp raw-z))
                                   (values oid raw-x raw-z nil)
                                   (%spot-coords +shared-room-place+ oid))
                             (declare (ignore seatp))
                             (when (and canon (realp sx-o) (realp sz-o))
                               (let ((dyn-p (or (search "bulletin" (string-downcase canon))
                                                (search "board" (string-downcase canon))
                                                (search "worktable" (string-downcase canon)))))
                                 (ignore-errors
                                   (observe-spatial-landmark kernel
                                                             :place +shared-room-place+
                                                             :landmark-id canon :label (or lbl canon)
                                                             :kind kind
                                                             :stability (if dyn-p "dynamic" "static")
                                                             :source "place:map"
                                                             :x sx-o :z sz-o)))))))))
                   (let* ((people-coords
                            (loop for e in others
                                  for ex = (and (hash-table-p e) (obj-get e "x"))
                                  for ez = (and (hash-table-p e) (obj-get e "z"))
                                  when (and (realp ex) (realp ez))
                                    collect (list (or (obj-get e "name") (obj-get e "member") "someone") ex ez)))
                          (local-pose (when (and (realp (obj-get b "x")) (realp (obj-get b "z"))
                                                 (realp (obj-get b "facing")))
                                        (list (obj-get b "x") (obj-get b "z") (obj-get b "facing") "local-body")))
                          (fview (ignore-errors
                                   (render-facing-view kernel +shared-room-place+ sx sz sf
                                                       :people people-coords
                                                       :pose-source (if self-entry "room-state" "local-body")
                                                       :alt-pose (and self-entry local-pose))))
                          (pmem (ignore-errors (render-place-memory kernel +shared-room-place+ :limit 4))))
                     (when fview (write-line fview o))
                     (when pmem (write-line pmem o)))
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
                   (write-line "room_grounding: near=<place> labels are floor positions only (not object state); what peers say is their own words, not what you saw — call look before repeating claims about the room." o)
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
           ;; The turn's own rendering already says when, where and who
           ;; ("[time room] Name: "); the line carries only what that does not:
           ;; the speaker's standing and whom they faced (2026-12-06: a second
           ;; "[time · room · Name (peer)]:" header doubled every peer line).
           (let ((stamped (format nil "[~a~@[, facing ~a~]] ~a"
                                  clean-role (and (stringp facing) (plusp (length facing)) facing) text)))
             (%visit-note-participant kernel +shared-room-place+ who :spoken t)
             (%resolve-room-questions kernel :who who :speaker speaker)
             (emit-percept kernel "room" "heard" "said" :subject (%room-token (or speaker who)) :salience 0.7d0)
             (receive-turn kernel :channel "room" :audience +shared-room-audience+
                           :speaker who :text stamped :origin origin))))
        ((member kind '("arrived" "left") :test #'equal)
         (when (equal kind "arrived")
           (%visit-note-participant kernel +shared-room-place+ who :spoken nil))
         (let ((line (format nil "~a (~a) ~a ~a."
                             who clean-role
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
  "^\\W*((i'?m |i am |i'?ll |i will |choosing to |i'?d rather )?(stay(ing)? quiet|keep(ing)? quiet|stay(ing)? silent)\\b|(quiet|silent)\\s*[:—–-])\\W*")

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

(defparameter *following-herself-seconds* 300
  "How recent her own last line must be for a thought of her own to hold its speech.")

(defun %following-herself-p (kernel thought)
  "True when THOUGHT is not a reply and her own line is the newest in its room,
said within *following-herself-seconds*."
  (and thought (not (equal (getf thought :origin) "responding"))
       (let ((last (sql-row (kernel-db kernel)
                            "SELECT kind,at FROM working_dialogue WHERE audience=?1 ORDER BY event_id DESC LIMIT 1"
                            (if (room-audience-p (getf thought :audience)) (getf thought :audience) +shared-room-audience+))))
         (and last (equal (first last) "reply")
              (< (- (now) (or (ignore-errors (parse-iso8601 (second last))) 0))
                 *following-herself-seconds*)))))

(defun %floor-taken-p (res)
  (and (hash-table-p res) (equal "floor-taken" (obj-get res "status"))))

(defun deliver-room-speech (kernel thought text)
  "Called from THOUGHT.LISP ANSWER for responding room-audience thoughts.
If stay_quiet was called on this thought, suppresses speech and returns
\"stayed-quiet\". Otherwise pushes TEXT to the room via *room-say-fn* and
records reply.delivered under the room audience."
  (let* ((tid (getf thought :id))
         (trimmed (string-trim '(#\Space #\Newline #\Tab) (strip-turn-time-echo (or text ""))))
         (struct-silent (multiple-value-list (parse-structured-silence trimmed)))
         (quiet (and (not (first struct-silent))
                     (plusp (length trimmed))
                     (%quiet-narration trimmed))))
    (cond
      ((room-quiet-p kernel tid) "stayed-quiet")
      ((zerop (length trimmed)) "concluded")
      ;; Already said with say_in_room: the final text is its wrap-up, not more
      ;; speech (Specter said the same thing twice in one thought, 2026-11-28).
      ((%said-in-room-p kernel tid) "concluded")
      ;; A thought of her own (not a reply) that would speak right after her own
      ;; line, with no one else speaking since, is following herself (Specter,
      ;; 12-13: a paused thought resumed one second after the room reply it gave
      ;; way to had answered the operator, read its own context rather than the
      ;; room's, and answered him again).
      ((%following-herself-p kernel thought)
       (%record-quiet-decision kernel tid (getf thought :audience) "stayed-quiet"
                               "my own line is the room's latest; nothing new to answer" nil)
       "stayed-quiet")
      ;; Structured silence sentinel [[SILENT: reason]] (bead v3-tbj):
      ((first struct-silent)
       (let ((why (second struct-silent)))
         (%record-quiet-decision kernel tid (getf thought :audience) "stayed-quiet"
                                 (if (plusp (length why)) why "chose not to speak") nil)
         "stayed-quiet"))
      (quiet
       (%record-quiet-decision kernel tid (getf thought :audience) "stayed-quiet"
                               (if (plusp (length quiet)) quiet "chose not to speak") nil)
       "stayed-quiet")
      ;; Fail closed ONLY on unmistakable internal-monologue wrap-ups (never
      ;; bare "this turn"/"this thought", which appear in legitimate replies
      ;; about how a turn felt; bead v3-tbj tracks a structured replacement).
      ((cl-ppcre:scan "(?i)\\b(the quiet turn already|nothing further is owed from this thought|nothing (was|got) done this turn)\\b" trimmed)
       (%record-quiet-decision kernel tid (getf thought :audience) "stayed-quiet"
                               "suppressed internal turn self-report" nil)
       "stayed-quiet")
      ;; Stage 4 fail-closed speech gate: if this thought had private/household
      ;; context in view and live hearers are now "outside" (e.g. a guest arrived
      ;; mid-thought), refuse direct speech instead of leaking private context.
      ((and (fboundp 'hearer-tier-speech-allowed-p)
            (not (hearer-tier-speech-allowed-p kernel thought :place "room")))
       (%record-quiet-decision kernel tid (getf thought :audience) "stayed-quiet"
                               "hearer-tier-changed: live hearers outside" nil)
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

;;; Room tools live in src/mind/space-tools.lisp.
