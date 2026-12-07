(in-package #:pai-v3.api)

;;; The loop (docs/design/one-loop.md, stage 2; Dagney, 2026-12-06).
;;;
;;; One thread per agent, beside the heartbeat. Each pass it drains what the
;;; agent's receptors put on the bus since the last pass, folds it into her
;;; situation (Gemini's situation.lisp, when present) and decides. Nothing
;;; outside it starts a thought for a place it owns.
;;;
;;; Stage 2a, this file: the loop takes over *who starts* room thoughts, with
;;; the room's own policies unchanged. Behind loop.room (off by default), the
;;; room stops starting thoughts on arrival; the room receptor publishes, and
;;; the loop's pass calls the same decisions the room used (an operator line is
;;; answered; a peer's line goes through room-gate; a contact or arrival through
;;; room-sense-notice). Stage 2b folds those gates into one attention policy
;;; over situation-pending; then the room's own thought starts are deleted.

(define-setting "loop.room"
  :type :boolean :default nil :group "Continuity"
  :description "The loop, not the room, decides when the shared room starts a thought (one-loop stage 2). Off: the room starts them on arrival, as before.")
(define-setting "loop.seconds"
  :type :integer :min 1 :max 30 :default 2 :group "Continuity"
  :description "How often the loop makes a pass when nothing wakes it sooner. A percept that wants attention (someone speaking to her) wakes it at once.")

(defun loop-owns-p (kernel place)
  "Whether the loop, not the place's own handler, starts thoughts for PLACE."
  (and (equal place "room") (eq t (ignore-errors (setting kernel "loop.room")))))

;;; Waking. A receptor publishing a percept that wants attention wakes the
;;; loop at once (bus.lisp calls loop-wake), so a reply is never a pass late.

(defvar *loop-lock* (bt:make-lock "loop"))
(defvar *loop-wakeup* (bt:make-condition-variable :name "loop"))
(defvar *loop-woken* nil)

(defun loop-wake ()
  (bt:with-lock-held (*loop-lock*)
    (setf *loop-woken* t)
    (bt:condition-notify *loop-wakeup*)))

(defvar *loop-cursor* (make-hash-table :test #'equal) "Agent id -> last bus seq the loop has passed.")

(defun %loop-cursor (kernel)
  (or (gethash (kernel-agent-id kernel) *loop-cursor*)
      ;; A fresh loop starts at the bus's present: what arrived before it ran
      ;; was already handled by the paths that ran then.
      (setf (gethash (kernel-agent-id kernel) *loop-cursor*)
            (or (sql-value (kernel-db kernel) "SELECT max(seq) FROM bus_percepts") 0))))

(defun %title (token) (if (and (stringp token) (plusp (length token))) (string-capitalize token) "Someone"))

;;; Stage 2a decisions: the room's policies, called by the loop.

(defun %loop-room-heard (kernel p)
  "A line heard in the room. The text stays in the heard record the percept
refers to (text_ref heard:<event id>)."
  (let* ((m (obj-get p "measurement"))
         (role (obj-get m "from_role"))
         (name (%title (obj-get m "name")))
         (ref (obj-get p "text_ref"))
         (heard-id (and (stringp ref) (uiop:string-prefix-p "heard:" ref)
                        (ignore-errors (parse-integer ref :start 6))))
         (heard (and heard-id (ignore-errors (event-by-id kernel heard-id))))
         (text (and heard (obj-get (event-payload heard) "text"))))
    (when heard-id
      (if (equal role "operator")
          (progn
            (ignore-errors (pai-v3.mind:apply-room-reflex kernel "said" :speaker "operator" :name name :role role :wake t))
            (request-thought kernel "responding" (format nil "~a spoke to you in the shared room." name)
                             :audience pai-v3.mind:+shared-room-audience+ :channel "room" :source-event-id heard-id))
          (multiple-value-bind (wake reason snapshot capped) (room-gate kernel name (or text ""))
            (ignore-errors (pai-v3.mind:apply-room-reflex kernel "said" :speaker (obj-get m "from") :name name :role role :wake wake))
            (if wake
                (request-thought kernel "responding" (format nil "~a spoke in the shared room, and it may be for you." name)
                                 :audience pai-v3.mind:+shared-room-audience+ :channel "room" :source-event-id heard-id)
                (ignore-errors (pai-v3.mind::%record-quiet-decision kernel nil pai-v3.mind:+shared-room-audience+
                                                                     (if capped "peer-cap-reached" "listened-quietly")
                                                                     reason snapshot))))))))

(defun %loop-room-sensed (kernel p)
  "A contact, an approach, a facing, an arrival: the room's notice decision."
  (let ((m (obj-get p "measurement")))
    (when *room-sense-hook*
      ;; The room reflex already emitted this percept on arrival.
      (let ((*room-percept-emitted* t))
      (funcall *room-sense-hook* kernel
               (obj "kind" "sensed" "delta" (obj-get p "kind")
                    "actor" (obj-get m "from") "name" (%title (obj-get m "name"))
                    "role" (if (equal (obj-get m "from_role") "operator") "operator" "peer")
                    "part" (obj-get m "part") "quality" (obj-get m "quality")
                    "mover" (if (eq t (obj-get m "self_moved")) t :false)
                    "distance_m" (obj-get m "distance_m")))))))

(defparameter +loop-sensed-kinds+
  '("touched" "bumped" "approached" "faced-me" "sat-beside" "pin-added")
  "Room percepts the notice decision considers (as room-heard's sensed branch did).")

;;; One pass.

(defun loop-pass (kernel)
  "Drain the bus since the last pass and decide. Returns how many percepts it passed."
  (let* ((after (%loop-cursor kernel))
         (percepts (pai-v3.mind::bus-read kernel :after after :limit 200)))
    (dolist (p percepts)
      ;; One room reply in flight at a time (the operator, 2026-12-06: two of
      ;; his lines 25 s apart started two of Aria's thoughts at once, and the
      ;; second, not seeing the first's reply, answered the same thing again).
      ;; A line arriving meanwhile is not passed yet: the cursor stays before it,
      ;; so the next pass takes it up once the reply has gone, and its thought
      ;; sees that reply.
      (when (and (equal (obj-get p "place") "room") (loop-owns-p kernel "room")
                 (equal (obj-get p "kind") "heard") (%room-reply-pending-p kernel))
        (return))
      (setf (gethash (kernel-agent-id kernel) *loop-cursor*) (obj-get p "seq"))
      ;; Her situation takes in everything she perceives (Gemini's half).
      (when (fboundp 'pai-v3.mind::situation-ingest)
        (ignore-errors (funcall 'pai-v3.mind::situation-ingest kernel p nil)))
      (when (and (equal (obj-get p "place") "room") (loop-owns-p kernel "room"))
        (ignore-errors
          (cond ((equal (obj-get p "kind") "heard") (%loop-room-heard kernel p))
                ((member (obj-get p "kind") +loop-sensed-kinds+ :test #'equal) (%loop-room-sensed kernel p))))))
    (when (fboundp 'pai-v3.mind::situation-tick)
      (ignore-errors (funcall 'pai-v3.mind::situation-tick kernel)))
    (length percepts)))

(defun start-loop (kernel running-p)
  "The loop thread: a pass every loop.seconds, or at once when woken."
  (%loop-cursor kernel)
  (bt:make-thread
   (lambda ()
     (loop while (funcall running-p)
           do (ignore-errors (loop-pass kernel))
              (bt:with-lock-held (*loop-lock*)
                (unless *loop-woken*
                  (bt:condition-wait *loop-wakeup* *loop-lock*
                                     :timeout (or (ignore-errors (setting kernel "loop.seconds")) 2)))
                (setf *loop-woken* nil))))
   :name "pai-v3 loop"))
