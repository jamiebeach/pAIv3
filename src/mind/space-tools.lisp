(in-package #:pai-v3.mind)

;;; Shared room tools (split out of src/mind/space.lisp to keep both files
;;; comfortably under the 1,200-line limit). Every tool re-reads live body &
;;; room state at call time.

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
                       (let* ((present (and (hash-table-p state) (obj-get state "present")))
                              (others (loop for e in present
                                            when (and (hash-table-p e) (not (%self-member-p kernel state e)))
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

(defun %normalize-room-target (place target)
  "Normalize natural-language spot names like \"bulletin board\" or \"the coffee table\"
to canonical spot ids (\"bulletin_board\", \"coffee_table\") when they match a spot
in PLACE; otherwise return TARGET unchanged so person names still match (v3-u6g.1)."
  (when (stringp target)
    (let* ((trimmed (string-trim '(#\Space #\Tab) target))
           (low (string-downcase trimmed))
           (bare (if (and (> (length low) 4) (string= "the " low :end2 4))
                     (string-trim '(#\Space #\Tab) (subseq low 4))
                     low))
           (underscored (substitute #\_ #\Space (substitute #\_ #\- bare))))
      (cond
        ((%spot-coords place trimmed) trimmed)
        ((%spot-coords place underscored) underscored)
        (t trimmed)))))

(defun %face-target (kernel target)
  "Turn her body to face TARGET (a present member or a spot in her room), kept
in body_state so everyone in the room sees the turn. Returns (values text
turned-p)."
  (multiple-value-bind (b state err) (%live-room-snapshot kernel)
    (declare (ignore err))
    (let* ((place (or (obj-get b "place") "home"))
           (target (or (%normalize-room-target place target) target))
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
                (facing (if (and (realp px) (realp pz) (>= (%distance-2d sx sz px pz) 0.10d0))
                            (atan (- px sx) (- pz sz))
                            (or (and (realp (obj-get b "facing")) (obj-get b "facing")) 0d0))))
           (set-body-pose kernel :place place :facing facing :gaze who)
           (values (format nil "Turned to face ~a." who) t)))
        (t
         (multiple-value-bind (canon tx tz seatp default-facing) (%spot-coords place target)
           (declare (ignore seatp))
           (if canon
               ;; Generic singularity guard: when already standing at TARGET (<0.25m),
               ;; atan(0,0) would spin south (0.0). Use the spot's declared :facing
               ;; (or keep current facing) in any place.
               (let* ((dist (%distance-2d sx sz tx tz))
                      (facing (if (< dist 0.25d0)
                                  (or default-facing
                                      (and (realp (obj-get b "facing")) (obj-get b "facing"))
                                      0d0)
                                  (atan (- tx sx) (- tz sz)))))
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
        (format nil "In this view (the room's own map, not your eyes): [fact_class=geometry+pose, authority=place:map] ~{~a~^; ~}." parts)))))

(defun %look-bulletin-pins-line (kernel toward in-view)
  "When looking at or seeing the bulletin_board, return a compact data block of
live pin_ids and captions so the agent can call examine_pin directly."
  (flet ((board-text-p (s)
           (when (stringp s)
             (let ((low (string-downcase s)))
               (or (search "bulletin" low) (search "board" low))))))
    (let* ((items (and (listp in-view) in-view))
           (saw-board (or (board-text-p toward)
                          (some (lambda (it)
                                  (if (hash-table-p it)
                                      (or (board-text-p (obj-get it "id"))
                                          (board-text-p (obj-get it "name"))
                                          (board-text-p (obj-get it "label")))
                                      (board-text-p it)))
                                items))))
      (when saw-board
        (multiple-value-bind (body room err)
            (ignore-errors (%live-room-snapshot kernel :fetch-room t))
          (declare (ignore body err))
          (let ((pins (and (hash-table-p room) (obj-get room "pins"))))
            (when (and (listp pins) pins)
              (let ((summary (format nil "snapshot-text: ~d pin~:p (~{~a~^; ~})"
                                     (length pins)
                                     (mapcar (lambda (pin)
                                               (format nil "~a: ~a"
                                                       (or (obj-get pin "pin_id") "?")
                                                       (let ((c (or (obj-get pin "caption") "")))
                                                         (if (> (length c) 45) (concatenate 'string (subseq c 0 45) "…") c))))
                                             (subseq pins 0 (min 4 (length pins)))))))
                (ignore-errors
                  (observe-spatial-landmark kernel
                                            :place +shared-room-place+
                                            :landmark-id "bulletin_board"
                                            :label "bulletin_board"
                                            :kind "board"
                                            :stability "dynamic"
                                            :source "self:look"
                                            :fact-class "contents"
                                            :authority "self:look"
                                            :summary summary)))
              (with-output-to-string (o)
                (write-line "Pins on the bulletin board [fact_class=contents, authority=room:pins] (live at this look; use examine_pin with pin_id to read/inspect):" o)
                (dolist (pin pins)
                  (when (hash-table-p pin)
                    (format o "- pin_id=~a [~a] from ~a: ~s~%"
                            (or (obj-get pin "pin_id") "?")
                            (or (obj-get pin "kind") "note")
                            (or (obj-get pin "name") "someone")
                            (or (obj-get pin "caption") ""))))))))))))

(define-tool "look"
  :description "Look around the shared room through your own eyes: one picture from where you stand, of what is really there now (the board and its photos, the Christmas tree, the window with the weather and the time of day, the radio, whoever is here). Give at to turn toward something first: bulletin_board, christmas_tree, window, radio, worktable, coffee_table, couch, bookshelf, doorway, or the name of someone present. To turn by a specific angle before looking, call face(turn='left'|'right', degrees=30) first. It is a glance: the picture is in front of you for this thought and then fades, unless you keep it."
  :summary "See the room through your own eyes, optionally toward something."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "at" (obj "type" "string" "description" "Optional: what to turn your head toward."))
                   "required" '())
  :run (lambda (kernel thought-id args)
         (or (%require-in-shared-room kernel)
             (let* ((raw-at (let ((s (string-trim '(#\Space #\Tab) (or (obj-get args "at") "")))) (and (plusp (length s)) s)))
                    (at (and raw-at (%normalize-room-target +shared-room-place+ raw-at))))
               ;; Turn for real first, so the room sees her look (the operator, 2026-11-29:
               ;; she said she saw the board while facing away from it).
               (when at (ignore-errors (%face-target kernel at)))
               (multiple-value-bind (res err) (%safe-room-call *room-glance-fn* kernel at)
                 (cond
                   (err (format nil "You could not look~@[ at ~a~]: ~a" at err))
                   ((not (and (hash-table-p res) (stringp (obj-get res "image_data"))))
                    "Nothing came into view.")
                   (t (let* ((toward (let ((l (obj-get res "looked_at"))) (and (stringp l) (plusp (length l)) l)))
                             (in-view (obj-get res "in_view"))
                             (in-view-line (%format-in-view-line in-view))
                             (pins-line (%look-bulletin-pins-line kernel toward in-view))
                             (id (ignore-errors
                                   (%room-glance-into-thought kernel thought-id (obj-get res "image_data") "your own eyes"
                                                              (format nil "A look around the shared room~@[ toward the ~a~]" toward)))))
                        (if id
                            (progn
                              (%resolve-room-questions kernel)
                              (format nil "You look~@[ toward the ~a~]. What you see is in front of you at your next step: the room as it is now, from where you stand (a glance, not archived) [fact_class=contents, authority=self:look].~@[~%~a~]~@[~%~a~]~@[~%(You asked to look at ~a, but it is not something in the room you can turn toward, so this is what is in front of you.)~]"
                                      toward in-view-line pins-line (and at (not toward) at)))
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
                 ((%following-herself-p kernel (and thought-id (thought-row kernel thought-id)))
                  (%record-quiet-decision kernel thought-id +shared-room-audience+ "stayed-quiet"
                                          "my own line is the room's latest; nothing new to answer" nil)
                  "Not said: your own line is the newest in the room and no one has spoken since, so whatever was asked there has been answered already. Speak again once someone else has.")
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
