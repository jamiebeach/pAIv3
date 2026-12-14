(in-package #:pai-v3.test)

;;; The shared room (v3-baw.4.3; docs/design/shared-room.md): presence, notes,
;;; and speech that reaches only those present and is never served again.

(defparameter *room-operator* (obj "principal_type" "operator" "auth_method" "passkey"))

(defmacro with-room ((k heard) &body body)
  "A kernel serving the room, with three synthetic peers; HEARD collects
(member . line) for every push."
  `(with-clock
     (with-temp-kernel (,k)
       (change-setting ,k "room.serve" t :origin *room-operator*)
       (change-setting ,k "room.speech_jitter_seconds" 0 :origin *room-operator*)   ; deliveries observed in order
       (dolist (p '(("p-alpha" "Alpha") ("p-beta" "Beta") ("p-gamma" "Gamma")))
         (append! ,k "fleet.peer.joined" (obj "peer_id" (first p) "name" (second p) "address" "http://synthetic.invalid" "how" "test")))
       (let* ((,heard '())
              (pai-v3.api::*room-deliver* (lambda (kernel member line) (declare (ignore kernel)) (push (cons member line) ,heard))))
         ,@body))))

(defun room-said-text-anywhere-p (state text)
  (search text (json-encode state)))

(deftest what-is-said-reaches-only-those-present
  (with-room (k heard)
    (pai-v3.api::room-join k "p-alpha")
    (pai-v3.api::room-join k "p-beta")
    (is (equal "arrived" (obj-get (cdr (first heard)) "kind")) "Alpha was told Beta came in")
    (setf heard '())
    (let ((r (pai-v3.api::room-say k "p-alpha" "The lamp is on, come sit.")))
      (is (equal '("p-beta") (obj-get r "heard_by")) "Beta, present, hears it; the speaker is not sent her own words"))
    (is (= 1 (length heard)))
    (is (equal "Alpha" (obj-get (cdr (first heard)) "name")))
    (is (search "lamp" (obj-get (cdr (first heard)) "text")))
    ;; Gamma was not there: she is sent nothing, and joining later finds no transcript.
    (is (not (find "p-gamma" heard :key #'car :test #'equal)))
    (let ((state (pai-v3.api::room-join k "p-gamma")))
      (is (eq t (obj-get state "you_are_here")))
      (is (= 3 (length (obj-get state "present"))))
      (is (not (room-said-text-anywhere-p state "lamp")) "a latecomer finds who is here, not what was said"))
    ;; Recorded with who was present, for the read rule; served by nothing.
    (is (equal "[\"p-alpha\",\"p-beta\"]"
               (sql-value (kernel-db k) "SELECT present FROM room_said ORDER BY event_id DESC LIMIT 1")))
    (is (not (sql-value (kernel-db k) "SELECT 1 FROM pragma_table_info('room_said') WHERE name='text' LIMIT 1"))
        "the projection keeps who heard a line, not the line")))

(deftest speech-reaches-each-agent-after-her-own-small-delay
  ;; the operator, 2026-11-30: jitter instead of wake limits.
  (with-room (k heard)
    (change-setting k "room.speech_jitter_seconds" 1 :origin *room-operator*)
    (pai-v3.api::room-join k "p-alpha")
    (pai-v3.api::room-join k "p-beta")
    (pai-v3.api::room-join k "p-gamma")
    (setf heard '())
    (let ((res (pai-v3.api::room-say k "p-alpha" "Morning, both.")))
      (is (equal 2 (length (obj-get res "heard_by"))) "both are counted as reached at once")
      (is (zerop (count-if (lambda (h) (equal "Morning, both." (ignore-errors (obj-get (cdr h) "text")))) heard)) "but neither has it yet"))
    (sleep 1.5)
    (let ((got (remove-if-not (lambda (h) (equal "Morning, both." (ignore-errors (obj-get (cdr h) "text")))) heard)))
      (is (= 2 (length got)) "each has it within the jitter")
      (is (equal '("p-beta" "p-gamma") (sort (mapcar #'car got) #'string<))
          "once each, to the right member: not twice to the last one (2026-11-30)"))))

(deftest one-member-holds-each-line-and-a-named-one-is-held-for-her
  ;; the operator, 2026-11-30: everyone hears, one holds the floor.
  (with-room (k heard)
    (pai-v3.api::room-join k pai-v3.api::+room-operator+)
    (pai-v3.api::room-join k "p-alpha")
    (pai-v3.api::room-join k "p-beta")
    (pai-v3.api::room-join k "p-gamma")
    (flet ((line-id (res) (declare (ignore res)) (sql-value (kernel-db k) "SELECT max(event_id) FROM room_said")))
      ;; A line to the room: the first to answer holds it.
      (pai-v3.api::room-say k pai-v3.api::+room-operator+ "Morning.")
      (let ((line (line-id nil)))
        (is (equal "said" (obj-get (pai-v3.api::room-say k "p-alpha" "Morning." :answering line) "status")) "the first answer is said")
        (let ((second (pai-v3.api::room-say k "p-beta" "Morning too." :answering line)))
          (is (equal "floor-taken" (obj-get second "status")) "the second is not")
          (is (search "Alpha" (obj-get second "reason")) "and she is told who holds it"))
        (is (equal "said" (obj-get (pai-v3.api::room-say k "p-alpha" "And one more thing." :answering line) "status"))
            "the holder may say more")
        (is (equal "said" (obj-get (pai-v3.api::room-say k "p-beta" "A new line of mine.") "status")) "a line answering nothing is free"))
      ;; A line that names someone: held for her.
      (pai-v3.api::room-say k pai-v3.api::+room-operator+ "Gamma, what do you think?")
      (let ((line (line-id nil)))
        (let ((other (pai-v3.api::room-say k "p-alpha" "I think so." :answering line)))
          (is (equal "floor-taken" (obj-get other "status")) "someone else may not jump in first")
          (is (search "Gamma" (obj-get other "reason"))))
        (is (equal "said" (obj-get (pai-v3.api::room-say k "p-gamma" "Yes." :answering line) "status")) "the one named answers")
        (let ((after (pai-v3.api::room-say k "p-alpha" "Agreed." :answering line)))
          (is (equal "floor-taken" (obj-get after "status")) "and then it is held by her"))))
    ;; Turned off, every answer is said.
    (change-setting k "room.floor_claim" :false :origin *room-operator*)
    (pai-v3.api::room-say k pai-v3.api::+room-operator+ "Another line.")
    (let ((line (sql-value (kernel-db k) "SELECT max(event_id) FROM room_said")))
      (is (equal "said" (obj-get (pai-v3.api::room-say k "p-alpha" "One." :answering line) "status")))
      (is (equal "said" (obj-get (pai-v3.api::room-say k "p-beta" "Two." :answering line) "status"))))))

(deftest a-line-to-everyone-takes-an-answer-from-each-in-turn
  ;; the operator, 2026-12-03: more than one may answer when I address everyone,
  ;; but not at the same time.
  (with-room (k heard)
    (pai-v3.api::room-join k pai-v3.api::+room-operator+)
    (pai-v3.api::room-join k "p-alpha")
    (pai-v3.api::room-join k "p-beta")
    (flet ((last-line () (sql-value (kernel-db k) "SELECT max(event_id) FROM room_said")))
      (pai-v3.api::room-say k pai-v3.api::+room-operator+ "Morning, everyone. How did you sleep?")
      (let ((line (last-line)))
        (is (equal "said" (obj-get (pai-v3.api::room-say k "p-alpha" "Well, thanks." :answering line) "status"))
            "the first answer is said at once")
        (let ((second (pai-v3.api::room-say k "p-beta" "Same here." :answering line)))
          (is (equal "queued" (obj-get second "status")) "the second waits its turn, not refused")
          (is (<= 1 (obj-get second "after_seconds") 8) "a few seconds after the first")
          (is (member "p-alpha" (coerce (obj-get second "heard_by") 'list) :test #'equal) "and says who will hear it"))
        (is (equal "floor-taken" (obj-get (pai-v3.api::room-say k "p-alpha" "And another." :answering line) "status"))
            "each answers once"))
      (is (pai-v3.api::%room-everyone-p (list (list "p-alpha" "Alpha") (list "p-beta" "Beta")) "Morning, all."
                                        pai-v3.api::+room-operator+ '())
          "', all' is to everyone")
      (is (pai-v3.api::%room-everyone-p (list (list "p-alpha" "Alpha") (list "p-beta" "Beta")) "Alpha, Beta, look."
                                        pai-v3.api::+room-operator+ '("p-alpha" "p-beta"))
          "so is naming everyone present")
      (is (not (pai-v3.api::%room-everyone-p (list (list "p-alpha" "Alpha") (list "p-beta" "Beta")) "That's all for today, Alpha."
                                             pai-v3.api::+room-operator+ '("p-alpha")))
          "'that's all' is not")
      (is (not (pai-v3.api::%room-everyone-p (list (list "p-alpha" "Alpha")) "Morning, everyone." "p-beta" '()))
          "and only the operator's lines are"))))

(deftest no-one-outside-the-room-can-be-heard
  (with-room (k heard)
    (pai-v3.api::room-join k "p-beta")
    (signals pai-v3.api::room-error (pai-v3.api::room-say k "p-alpha" "Through the wall?"))
    (is (null heard) "no telepathy: talk happens only between those in the room")
    (signals pai-v3.api::room-error (pai-v3.api::room-say k "p-beta" "   "))))

(deftest a-note-waits-in-an-empty-room-and-is-read-on-purpose
  (with-room (k heard)
    (pai-v3.api::room-join k "p-alpha")
    (let ((id (obj-get (pai-v3.api::room-leave-note k "p-alpha" "Back at six; the book is on the table." :spot "table") "note_id")))
      (pai-v3.api::room-leave k "p-alpha")
      (is (null (pai-v3.api::room-present k)) "the room is empty")
      (advance 3600)
      (let ((state (pai-v3.api::room-join k "p-beta")))
        (is (= 1 (length (obj-get state "notes"))) "the note is still there an hour later")
        (let ((note (first (obj-get state "notes"))))
          (is (equal "Alpha" (obj-get note "from")))
          (is (equal "table" (obj-get note "spot")))
          (is (not (room-said-text-anywhere-p state "book")) "seen as a note, not read")))
      (is (search "book" (obj-get (pai-v3.api::room-read-note k "p-beta" id) "text")) "reading it is a deliberate act")
      (pai-v3.api::room-take-note k "p-beta" id)
      (is (null (pai-v3.api::room-notes k)))
      (signals pai-v3.api::room-error (pai-v3.api::room-read-note k "p-gamma" id) "and no one outside can read one"))))

(deftest the-operator-drops-a-note-on-a-named-spot-while-present
  (with-room (k heard)
    (signals pai-v3.api::room-error (pai-v3.api::room-operator-leave-note k "Back soon.")
             "only while present, like anyone")
    (pai-v3.api::room-join k pai-v3.api::+room-operator+)
    (signals pai-v3.api::room-error (pai-v3.api::room-operator-leave-note k "Hi." :spot "fridge")
             "a spot the room does not have is refused")
    (signals pai-v3.api::room-error (pai-v3.api::room-operator-leave-note k (make-string 501 :initial-element #\a))
             "a line, not a letter")
    (let ((id (obj-get (pai-v3.api::room-operator-leave-note k "Coffee's on." :spot "Worktable") "note_id")))
      (pai-v3.api::room-join k "p-alpha")
      (let ((note (find id (pai-v3.api::room-notes k) :key (lambda (n) (obj-get n "note_id")) :test #'equal)))
        (is note "the note lies in the room")
        (is (equal "worktable" (obj-get note "spot")) "on the spot's own name")
        (is (not (search "Coffee" (format nil "~a" (pai-v3.api::room-notes k)))) "seen as a note, not read"))
      (is (search "Coffee" (obj-get (pai-v3.api::room-read-note k "p-alpha" id) "text")) "read on purpose")
      (is (obj-get (pai-v3.api::room-operator-leave-note k "No spot named.") "note_id") "the spot is optional")
      (pai-v3.api::room-take-note k pai-v3.api::+room-operator+ id)
      (is (not (find id (pai-v3.api::room-notes k) :key (lambda (n) (obj-get n "note_id")) :test #'equal))
          "and she can pick it back up"))))

(deftest the-shared-room-link-goes-where-the-browser-can-reach-it
  (with-temp-kernel (k)
    (is (equal "http://localhost:8093/room-view" (pai-v3.api::room-view-url k "localhost:8090")) "this host, the room's port")
    (is (equal "http://pai.local:8093/room-view" (pai-v3.api::room-view-url k "pai.local")) "a host with no port")
    (is (equal "http://[::1]:8093/room-view" (pai-v3.api::room-view-url k "[::1]:8091")) "an IPv6 host keeps its brackets")
    (is (null (pai-v3.api::room-view-url k nil)) "no host, no guess")
    (change-setting k "room.view_url" "https://room.example.ts.net/room-view" :origin *room-operator*)
    (is (equal "https://room.example.ts.net/room-view" (pai-v3.api::room-view-url k "localhost:8090")) "the setting wins")))

(deftest a-member-who-stops-answering-is-gone-not-frozen
  (with-room (k heard)
    (pai-v3.api::room-join k "p-alpha")
    (pai-v3.api::room-join k "p-beta")
    (advance 120)
    (pai-v3.api::room-here k "p-alpha")
    (advance 120)
    (pai-v3.api::room-sweep k)
    (is (equal '("p-alpha") (mapcar #'first (pai-v3.api::room-present k))) "Beta went quiet past the limit and is shown gone")
    (is (equal "gone" (obj-get (event-payload (event-by-id k (first (latest-event-ids k "room.left" 1)))) "why")))
    (signals pai-v3.api::room-error (pai-v3.api::room-here k "p-beta") "she must join again")))

(deftest everyone-present-is-told-who-came-in-the-operator-too
  ;; the operator, 2026-11-27: "they should be made aware of my presence."
  (with-room (k heard)
    (change-setting k "operator.name" "Sam" :origin *room-operator*)
    (pai-v3.api::room-join k "p-alpha")
    (pai-v3.api::room-join k "operator")
    (let ((told (find "p-alpha" heard :key #'car :test #'equal)))
      (is told "Alpha, present, is told")
      (is (equal "arrived" (obj-get (cdr told) "kind")))
      (is (equal "Sam" (obj-get (cdr told) "name")) "by the operator's name"))
    (setf heard '())
    (pai-v3.api::room-say k "operator" "Hello, both of you.")
    (is (equal "said" (obj-get (cdr (first heard)) "kind")))
    (is (equal "Sam" (obj-get (cdr (first heard)) "name")))
    (setf heard '())
    (pai-v3.api::room-leave k "operator")
    (is (equal "left" (obj-get (cdr (first heard)) "kind")) "and told when he goes")))

(deftest only-the-room-instance-answers
  (with-temp-kernel (k)
    (is (not (eq t (setting k "room.serve"))) "every agent ships the code with the room off")
    (pai-v3.api::room-sweep k)
    (is (null (latest-event-ids k "room.left" 1)))))

(defmacro with-member ((k calls) &body body)
  "A member kernel paired with a synthetic room; CALLS collects (path . payload)
for every signed call, which the stub answers."
  `(with-clock
     (with-temp-kernel (,k)
       (append! ,k "fleet.peer.joined" (obj "peer_id" "room-1" "name" "Shared room" "address" "http://room.invalid" "how" "test"))
       (append! ,k "fleet.peer.joined" (obj "peer_id" "p-beta" "name" "Beta" "address" "http://beta.invalid" "how" "test"))
       (let ((,calls '()) (orig (fdefinition 'pai-v3.api::%fleet-http)))
         (unwind-protect
              (progn (setf (fdefinition 'pai-v3.api::%fleet-http)
                           (lambda (kernel address path payload &rest more) (declare (ignore kernel address more))
                             (push (cons path payload) ,calls)
                             (if (equal path "/room/here") (error "You are not in the shared room; join first.") (obj "status" "ok"))))
                     ,@body)
           (setf (fdefinition 'pai-v3.api::%fleet-http) orig))))))

(deftest only-the-paired-room-may-push-and-only-while-she-is-there
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")) (beta (pai-v3.api::fleet-peer k "p-beta"))
          (line (obj "kind" "said" "room" "the shared room" "speaker" "p-beta" "name" "Beta" "text" "Anyone here?" "at" (now-iso8601))))
      (signals pai-v3.api::room-error (pai-v3.api::room-heard k beta line) "a peer cannot pose as the room")
      (pai-v3.api::room-heard k room line)
      (is (null (sql-value (kernel-db k) "SELECT 1 FROM working_dialogue WHERE audience=?1 LIMIT 1" "room:commons"))
          "not in the room: nothing heard")
      (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable")
      (pai-v3.api::room-heard k room line)
      (is (search "Anyone here?" (sql-value (kernel-db k) "SELECT rendered FROM working_dialogue WHERE audience=?1 ORDER BY event_id DESC LIMIT 1" "room:commons")))
      (let ((origin (obj-get (event-payload (event-by-id k (first (latest-event-ids k "turn.received" 1)))) "origin")))
        (is (equal "peer" (obj-get origin "principal_type")) "the room's word about a speaker is never an operator credential"))
      (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "operator" "name" "Sam" "text" "Hello" "at" (now-iso8601)))
      (let ((origin (obj-get (event-payload (event-by-id k (first (latest-event-ids k "turn.received" 1)))) "origin")))
        (is (equal "peer" (obj-get origin "principal_type")) "not even when it says the operator spoke")
        (is (equal "operator" (obj-get origin "said_by")) "who it says spoke is kept as its claim")))))

(deftest a-member-checks-in-from-the-runtime-and-rejoins-when-shown-gone
  (with-member (k calls)
    (pai-v3.api::room-checkin k)
    (is (null calls) "not in the room: no check-in")
    (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable")
    (clrhash pai-v3.api::*room-last-checkin*)
    (pai-v3.api::room-checkin k)
    (is (equal '("/room/join" "/room/here") (mapcar #'car calls)) "the room said she was gone, so she joined again")
    (setf calls '())
    (pai-v3.api::room-checkin k)
    (is (null calls) "and not again within the minute")))

(deftest the-room-sees-only-her-public-body-and-only-while-she-is-there
  ;; Angel, 2026-11-27: an allow-list, worn pieces only, the plugin decides files.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")) (beta (pai-v3.api::fleet-peer k "p-beta"))
          (pai-v3.api::*room-asset-fn* (lambda (kernel path) (declare (ignore kernel))
                                         (and (equal path "model.vrm") (values (coerce #(1 2 3) '(vector (unsigned-byte 8))) "model/gltf-binary")))))
      (signals pai-v3.api::room-error (pai-v3.api::room-body k room) "not in the room: nothing")
      (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable" :wearing "grey sweater, charm:private")
      (signals pai-v3.api::room-error (pai-v3.api::room-body k beta) "only the room may ask")
      (let ((body (pai-v3.api::room-body k room)))
        (is (equal "worktable" (obj-get body "spot")))
        (is (not (search "charm" (json-encode body))) "a private piece never leaves her kernel"))
      (is (= 3 (length (pai-v3.api::room-asset k room "model.vrm"))))
      (is (null (pai-v3.api::room-asset k room "wardrobe/closet.glb")) "a file the plugin does not allow is not served")
      (signals pai-v3.api::room-error (pai-v3.api::room-asset k room "../ledger.db")))))

(deftest the-operator-speaking-in-the-room-wakes-a-reply-and-a-peer-does-not
  ;; the operator, 2026-11-27: "Should Specter have responded when I said hello?"
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")))
      (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable")
      (flet ((replies () (sql-rows (kernel-db k) "SELECT id,audience FROM thoughts WHERE origin=?1 LIMIT 10" "responding")))
        (let ((orig-decide (fdefinition 'pai-v3.mind::decide)) (orig-profile (fdefinition 'pai-v3.api::%room-gate-profile)))
          (unwind-protect
               (progn
                 (setf (fdefinition 'pai-v3.api::%room-gate-profile) (lambda (kernel) (declare (ignore kernel)) nil)
                       (fdefinition 'pai-v3.mind::decide)
                       (lambda (&rest args) (declare (ignore args))
                         (obj "answers" (obj "r0" (obj "probabilities" (obj "0" 0.95d0 "1" 0.04d0 "2" 0.01d0))))))
                 (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "p-beta" "name" "Beta" "text" "Nice lamp." "at" (now-iso8601)))
                 (is (null (replies)) "a line clearly not for her is heard, not answered")
                 (is (search "not for me" (sql-value (kernel-db k) "SELECT reason FROM room_quiet_log ORDER BY id DESC LIMIT 1"))
                     "and the choice is recorded with its reason")
                 (let ((b (pai-v3.mind:body-now k)))
                   (is (equal "listening" (obj-get b "posture")) "quiet listen sets listening posture on her own body")
                   (is (equal "Beta" (obj-get b "gaze")) "quiet listen shifts gaze toward speaker")))
            (setf (fdefinition 'pai-v3.mind::decide) orig-decide (fdefinition 'pai-v3.api::%room-gate-profile) orig-profile)))
        (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "operator" "name" "Sam" "text" "Hello" "at" (now-iso8601)))
        (is (= 1 (length (replies))) "his hello starts a reply")
        (is (equal "room:commons" (second (first (replies)))) "under the room's audience, never the operator's")
        (is (equal "visitor" (obj-get (pai-v3.mind:body-now k) "gaze")) "operator speaking shifts gaze to visitor")))))

(deftest the-floor-gate-leans-to-waking-and-caps-peer-wakes
  (with-member (k calls)
    (let ((orig-decide (fdefinition 'pai-v3.mind::decide)) (orig-profile (fdefinition 'pai-v3.api::%room-gate-profile))
          (p0 0.1d0))
      (unwind-protect
           (progn
             (setf (fdefinition 'pai-v3.api::%room-gate-profile) (lambda (kernel) (declare (ignore kernel)) nil)
                   (fdefinition 'pai-v3.mind::decide)
                   (lambda (&rest args) (declare (ignore args))
                     (if (eq p0 :fail) (error "judge down") (obj "answers" (obj "r0" (obj "probabilities" (obj "0" p0))))))
                   (gethash (kernel-agent-id k) pai-v3.api::*room-peer-wakes*) nil)
             (is (pai-v3.api::room-gate k "Beta" "Specter, what do you think?") "likely for her: wake")
             (setf p0 0.7d0)
             (is (pai-v3.api::room-gate k "Beta" "Hmm.") "unsure, under the bar: still wake")
             (setf p0 :fail)
             (is (pai-v3.api::room-gate k "Beta" "Hello?") "the judge unavailable: wake, a missed turn is worse")
             (setf p0 0.1d0)
             (dotimes (i 3) (pai-v3.api::room-gate k "Beta" "And you?"))
             (multiple-value-bind (wake reason snap capped) (pai-v3.api::room-gate k "Beta" "And again?")
               (declare (ignore snap))
               (is (not wake) "past six peer-woken replies in ten minutes she only listens")
               (is (search "replies to peers" reason))
               (is capped "cap status flag set for self-visibility"))
             (multiple-value-bind (used limit window capped-p) (pai-v3.api::room-peer-wake-status k)
               (is (= 6 used))
               (is (= 6 limit))
               (is (= 600 window))
               (is capped-p))
             ;; Capped, a peer's line waits as a candidate instead of being
             ;; taken and dropped; the operator's never waits on the peer cap.
             (pai-v3.mind::bus-publish k "room" "heard" :observation-id "room:line:901" :place "room"
                                       :source-tier "household" :measurement (obj "from_role" "peer" "name" "aria"))
             (pai-v3.mind::bus-publish k "room" "heard" :observation-id "room:line:902" :place "room"
                                       :source-tier "household" :measurement (obj "from_role" "operator" "name" "sam"))
             (multiple-value-bind (ok why)
                 (pai-v3.api::%room-reply-budget-ok-p k (pai-v3.mind:make-focus-candidate :id "room:line:901" :policy-ref "room-reply") nil (now))
               (is (not ok) "a capped peer line waits")
               (is (search "peer-cap" why)))
             (is (pai-v3.api::%room-reply-budget-ok-p k (pai-v3.mind:make-focus-candidate :id "room:line:902" :policy-ref "room-reply") nil (now))
                 "the operator is not held by the peer cap")
             ;; room-heard records distinct peer-cap-reached kind when cap trips
             (let ((room (pai-v3.api::fleet-peer k "room-1")))
               (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable")
               (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "p-beta" "name" "Beta" "text" "One more?" "at" (now-iso8601)))
               (is (equal "peer-cap-reached" (sql-value (kernel-db k) "SELECT kind FROM room_quiet_log ORDER BY id DESC LIMIT 1"))))
             (advance 700)
             (is (pai-v3.api::room-gate k "Beta" "Still there?") "the cap clears with time")
             (is (pai-v3.api::%room-reply-budget-ok-p k (pai-v3.mind:make-focus-candidate :id "room:line:901" :policy-ref "room-reply") nil (now))
                 "and the waiting line is taken up")
             ;; Active peer volley wind-down: after 3 peer wakes in 3m, p0=0.70 winds down quietly
             (setf (gethash (kernel-agent-id k) pai-v3.api::*room-peer-wakes*) nil p0 0.1d0)
             (dotimes (i 3) (pai-v3.api::room-gate k "Beta" "Ping?"))
             (setf p0 0.70d0)
             (multiple-value-bind (wake reason) (pai-v3.api::room-gate k "Beta" "Sounds good!")
               (is (not wake) "active peer volley winds down closing remarks at 0.70 instead of chasing last word")
               (is (search "volley wind-down" reason)))
             ;; Pending room reply coalesces overlapping peer lines
             (pai-v3.mind:request-thought k "responding" "answering" :audience pai-v3.mind:+shared-room-audience+ :channel "room")
             (setf p0 0.05d0)
             (multiple-value-bind (wake reason) (pai-v3.api::room-gate k "Gamma" "Also...")
               (is (not wake) "overlapping peer line waits when a room reply is already pending")
               (is (search "already composing" reason))))
        (setf (fdefinition 'pai-v3.mind::decide) orig-decide (fdefinition 'pai-v3.api::%room-gate-profile) orig-profile)))))

(deftest free-time-is-invited-to-the-room-only-when-someone-is-there
  ;; Angel, 2026-11-28: an aim only reaches the room if free time sometimes goes there.
  (with-member (k calls)
    (let ((present '()) (orig (fdefinition 'pai-v3.api::%fleet-http)) (me (pai-v3.api::fleet-agent-id k)))
      (unwind-protect
           (progn
             (setf (fdefinition 'pai-v3.api::%fleet-http)
                   (lambda (kernel address path payload &rest more) (declare (ignore kernel address payload more))
                     (if (equal path "/room/state")
                         (obj "present" (mapcar (lambda (p) (obj "member" (first p) "name" (second p))) present))
                         (obj "status" "ok"))))
             (is (null (pai-v3.api::room-invitation k)) "an empty room is not offered")
             (setf present (list (list me "Me")))
             (is (null (pai-v3.api::room-invitation k)) "nor a room with only herself in it")
             (setf present (list (list "p-beta" "Beta") (list "p-gamma" "Gamma")))
             (let ((line (pai-v3.api::room-invitation k)))
               (is (search "Beta and Gamma are there now" line) line)
               (is (search "Only if you want to" line) "an invitation, never an instruction"))
             (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable")
             (is (null (pai-v3.api::room-invitation k)) "not when she is already in the room"))
        (setf (fdefinition 'pai-v3.api::%fleet-http) orig)))))

(deftest room-atmosphere-computes-time-of-day-and-caches-optional-weather
  (with-room (k pushed)
    (declare (ignorable pushed))
    (let ((pai-v3.api::*room-weather-cache* nil)
          (pai-v3.api::*room-weather-fetching* nil)
          (fetches 0))
      ;; Without weather coords configured, time-of-day lighting still works cleanly.
      (multiple-value-bind (day-light day-atmo) (pai-v3.api::%room-atmosphere k :hour 13.5d0)
        (is (equal "afternoon daylight" day-light))
        (is (equal "afternoon" (obj-get day-atmo "part_of_day")))
        (is (eq :false (obj-get day-atmo "indoor_light")))
        (is (null (obj-get day-atmo "weather"))))
      (multiple-value-bind (night-light night-atmo) (pai-v3.api::%room-atmosphere k :hour 21.0d0)
        (is (equal "night, warm indoor light" night-light))
        (is (equal "night" (obj-get night-atmo "part_of_day")))
        (is (eq t (obj-get night-atmo "indoor_light"))))
      ;; With synthetic regional coords + mock fetcher, weather caches across calls and fails quietly.
      (change-setting k "room.weather_lat" "45.00" :origin *room-operator*)
      (change-setting k "room.weather_lon" "-75.00" :origin *room-operator*)
      (let ((pai-v3.api::*room-weather-fetch-fn*
              (lambda (lat lon)
                (declare (ignore lat lon))
                (incf fetches)
                (obj "weather" "rain" "weather_label" "rain" "temp_c" 5 "is_day" t))))
        (multiple-value-bind (rain-light rain-atmo) (pai-v3.api::%room-atmosphere k :hour 14.0d0)
          (is (= 1 fetches))
          (is (equal "afternoon, warm indoor light" rain-light) "rainy afternoon turns the warm interior light on")
          (is (equal "rain" (obj-get rain-atmo "weather")))
          (is (eql 5 (obj-get rain-atmo "temp_c"))))
        ;; Second call within refresh TTL reuses RAM cache with zero extra fetches
        (pai-v3.api::%room-atmosphere k :hour 14.0d0)
        (is (= 1 fetches) "weather cache avoids repeated fetches within TTL"))
      ;; Offline/failing fetch returns nil cleanly without raising
      (setf pai-v3.api::*room-weather-cache* nil)
      (let ((pai-v3.api::*room-weather-fetch-fn* (lambda (lat lon) (declare (ignore lat lon)) (error "offline"))))
        (multiple-value-bind (ok-light ok-atmo) (pai-v3.api::%room-atmosphere k :hour 10.0d0)
          (is (equal "morning daylight" ok-light))
          (is (null (obj-get ok-atmo "weather")) "offline weather fails quietly")))
      ;; room-state includes light and atmosphere for present members
      (let ((st (pai-v3.api::room-state k "a")))
        (is (stringp (obj-get st "light")))
        (is (hash-table-p (obj-get st "atmosphere")))))))

(deftest room-radio-enforces-allowlist-caches-hourly-and-serves-via-interact
  (with-room (k pushed)
    (let ((pai-v3.api::*room-radio-cache* nil)
          (pai-v3.api::*room-radio-fetching* nil)
          (fetches 0)
          (voice-calls 0)
          (rss "<rss><channel><item><title><![CDATA[Deep-sea vent shrimp found &amp; catalogued]]></title><description><p>Biologists mapped a new vent colony.</p></description></item></channel></rss>"))
      ;; Disabled by default when no feeds or allowlist configured
      (is (null (pai-v3.api::room-radio-summary k)))
      (pai-v3.api::room-join k "p-alpha")
      (setf pushed '())
      ;; Configure 2 feeds, only 1 on explicit host allowlist
      (change-setting k "room.radio_allowed_hosts" "good.example.org" :origin *room-operator*)
      (change-setting k "room.radio_feeds" "https://good.example.org/rss.xml, https://blocked.example.net/rss.xml" :origin *room-operator*)
      (let ((pai-v3.api::*room-radio-fetch-fn*
              (lambda (url)
                (incf fetches)
                (is (search "good.example.org" url) "only allowlisted feed hosts are ever requested")
                rss))
            (pai-v3.api::*room-radio-host-fn*
              (lambda (kk stories)
                (declare (ignore kk))
                (incf voice-calls)
                (values (obj-get (first stories) "title")
                        "On the hour: marine biologists mapped a newly discovered deep-sea vent colony."))))
        (let ((st (pai-v3.api::room-state k "p-alpha")))
          (is (= 1 fetches))
          (is (= 1 voice-calls))
          (is (null pushed) "radio broadcast is passive and NEVER auto-wakes or pushes to members")
          (let ((r (obj-get st "radio")))
            (is (hash-table-p r))
            (is (equal "Milo" (obj-get r "host")))
            (is (search "Deep-sea vent shrimp found & catalogued" (obj-get r "headline")))
            (is (null (obj-get r "bulletin")) "full bulletin stays out of room-state until pulled")))
        ;; Second call within TTL uses RAM cache cleanly
        (pai-v3.api::room-radio-summary k)
        (is (= 1 fetches))
        (is (= 1 voice-calls))
        ;; interact(object="radio", action="listen") delivers the full broadcast to a present member
        (let ((res (pai-v3.api::room-interact k "p-alpha" "radio" "listen")))
          (is (equal "playing" (obj-get res "status")))
          (is (search "marine biologists" (obj-get res "bulletin")))))
      ;; Sleeping local model (nil return) fails quietly with no bulletin
      (setf pai-v3.api::*room-radio-cache* nil)
      (let ((pai-v3.api::*room-radio-fetch-fn* (lambda (url) (declare (ignore url)) rss))
            (pai-v3.api::*room-radio-host-fn* (lambda (kk stories) (declare (ignore kk stories)) (values nil nil))))
        (is (null (pai-v3.api::room-radio-summary k)) "sleeping local model yields no bulletin cleanly")
        (let ((quiet (pai-v3.api::room-interact k "p-alpha" "radio" "listen")))
          (is (equal "quiet" (obj-get quiet "status"))))))))

(deftest sponsor-segments-are-the-operators-words-labeled-as-sponsored
  ;; the operator, 2026-11-29: his own segments, mixed in and labeled, so the agents
  ;; know a person with a message wrote them.
  (let ((parsed (pai-v3.api::%parse-radio-sponsors
                 (format nil "Moonlight Tea Co.~%Slow evenings are worth keeping.~%Steep, sit, notice.~%---~%~%Blank Read~%   ~%---~%Northern Lamps~%Light the room for whoever comes in.~%"))))
    (is (= 2 (length parsed)) "a block without a read is skipped")
    (is (equal "Moonlight Tea Co." (car (first parsed))))
    (is (equal "Slow evenings are worth keeping. Steep, sit, notice." (cdr (first parsed))) "lines run together as one read")
    (is (null (pai-v3.api::%choose-radio-sponsor parsed 25 25 nil)) "a roll at or over the share: no sponsor")
    (is (pai-v3.api::%choose-radio-sponsor parsed 25 24 nil) "under it: one")
    (is (null (pai-v3.api::%choose-radio-sponsor parsed 0 0 nil)) "a share of 0 turns them off")
    (dotimes (i 10)
      (is (equal "Northern Lamps" (car (pai-v3.api::%choose-radio-sponsor parsed 100 0 (first parsed))))
          "never the same read twice running"))
    (is (equal (first parsed) (pai-v3.api::%choose-radio-sponsor (list (first parsed)) 100 0 (first parsed)))
        "unless it is the only one"))
  (with-room (k pushed)
    (declare (ignorable pushed))
    (let ((pai-v3.api::*room-radio-cache* nil)
          (pai-v3.api::*room-radio-fetching* nil)
          (pai-v3.api::*room-radio-last-sponsor* nil)
          (rss "<rss><channel><item><title>Comet passes</title><description>A bright comet.</description></item></channel></rss>"))
      (pai-v3.api::room-join k "p-alpha")
      (change-setting k "room.radio_allowed_hosts" "good.example.org" :origin *room-operator*)
      (change-setting k "room.radio_feeds" "https://good.example.org/rss.xml" :origin *room-operator*)
      (let ((pai-v3.api::*room-radio-fetch-fn* (lambda (url) (declare (ignore url)) rss))
            (pai-v3.api::*room-radio-host-fn* (lambda (kk stories) (declare (ignore kk)) (values (obj-get (first stories) "title") "A comet passes tonight.")))
            (pai-v3.api::*room-radio-sponsors-fn* (lambda (kk) (declare (ignore kk)) (list (cons "Moonlight Tea Co." "Steep, sit, notice."))))
            (pai-v3.api::*room-radio-roll-fn* (lambda () 0)))
        (let ((r (obj-get (pai-v3.api::room-state k "p-alpha") "radio")))
          (is (equal "Moonlight Tea Co." (obj-get r "sponsor")) "the room shows the bulletin is sponsored, and by whom"))
        (let ((res (pai-v3.api::room-interact k "p-alpha" "radio" "listen")))
          (is (search "A comet passes tonight." (obj-get res "bulletin")) "the news is still the news")
          (is (search "This hour is brought to you by Moonlight Tea Co. Steep, sit, notice." (obj-get res "bulletin"))
              "and the read is his words, verbatim, introduced as sponsored")
          (is (equal "Moonlight Tea Co." (obj-get res "sponsor")))))
      (setf pai-v3.api::*room-radio-cache* nil)
      (let ((pai-v3.api::*room-radio-fetch-fn* (lambda (url) (declare (ignore url)) rss))
            (pai-v3.api::*room-radio-host-fn* (lambda (kk stories) (declare (ignore kk)) (values (obj-get (first stories) "title") "A comet passes tonight.")))
            (pai-v3.api::*room-radio-sponsors-fn* (lambda (kk) (declare (ignore kk)) (list (cons "Moonlight Tea Co." "Steep, sit, notice."))))
            (pai-v3.api::*room-radio-roll-fn* (lambda () 99)))
        (let ((res (pai-v3.api::room-interact k "p-alpha" "radio" "listen")))
          (is (not (search "brought to you" (obj-get res "bulletin"))) "most hours carry no sponsor")
          (is (eq :null (obj-get res "sponsor"))))))))

(deftest a-look-is-one-frame-from-her-own-eyes-only-while-she-is-here
  ;; the operator, 2026-11-29: the agents see the room through their own eyes.
  (with-room (k pushed)
    (declare (ignorable pushed))
    (let* ((pai-v3.api::*room-eye-last* (make-hash-table :test 'equal))
           (pai-v3.api::*room-eye-looks* (make-hash-table :test 'equal))
           (pai-v3.api::*room-eye-busy* nil)
           (rendered '())
           (pai-v3.api::*room-eye-render-fn*
             (lambda (url token)
               (push url rendered)
               ;; What the headless page does: read its look, send one frame back.
               (let ((look (pai-v3.api::%room-eye-look token)))
                 (is look "the token opens the look while it is being rendered")
                 (setf (getf (gethash token pai-v3.api::*room-eye-looks*) :result)
                       (obj "image" "data:image/jpeg;base64,/9j/AA==" "looked_at" (or (getf look :at) "")))))))
      (signals pai-v3.api::room-error (pai-v3.api::room-glance k "p-alpha" "window") "no look from outside the room")
      (pai-v3.api::room-join k "p-alpha")
      (let ((res (pai-v3.api::room-glance k "p-alpha" "Window")))
        (is (equal "data:image/jpeg;base64,/9j/AA==" (obj-get res "image_data")) "one frame comes back")
        (is (equal "window" (obj-get res "looked_at")))
        (is (search "m=p-alpha" (first rendered)) "from her own vantage")
        (is (search "at=window" (first rendered)) "turned toward what she asked")
        (is (search "http://127.0.0.1:" (first rendered)) "rendered on this instance, on loopback"))
      (is (zerop (hash-table-count pai-v3.api::*room-eye-looks*)) "the token is gone once the look is over")
      (is (null pai-v3.api::*room-eye-busy*))
      (signals pai-v3.api::room-error (pai-v3.api::room-glance k "p-alpha") "not a stream: one look, then a pause")
      (advance (1+ pai-v3.api::*room-eye-every-seconds*))
      (let ((pai-v3.api::*room-eye-render-fn*
              (lambda (url token) (declare (ignore url))
                (setf (getf (gethash token pai-v3.api::*room-eye-looks*) :result) (obj "error" "her body did not load")))))
        (signals pai-v3.api::room-error (pai-v3.api::room-glance k "p-alpha") "a failed render says so")
        (is (null pai-v3.api::*room-eye-busy*) "and frees the eyes for the next look")))))

(deftest a-persistent-renderer-takes-looks-from-the-queue
  ;; the operator, 2026-11-29: the ThinkStation's GPU renders looks; headless only when it is not there.
  (with-room (k pushed)
    (declare (ignorable pushed))
    ;; Globals, not bindings: the renderer runs in another thread.
    (clrhash pai-v3.api::*room-eye-last*)
    (clrhash pai-v3.api::*room-eye-looks*)
    (setf pai-v3.api::*room-eye-queue* '()
          pai-v3.api::*room-eye-busy* nil
          pai-v3.api::*room-eye-renderer-seen* (get-universal-time))
    (progn
      (pai-v3.api::room-join k "p-alpha")
      ;; The renderer: takes the next look off the queue and answers it.
      (let ((thread (bt:make-thread
                     (lambda ()
                       (loop repeat 50
                             for tok = (bt:with-lock-held (pai-v3.api::*room-eye-lock*) (pop pai-v3.api::*room-eye-queue*))
                             when tok do (bt:with-lock-held (pai-v3.api::*room-eye-lock*)
                                           (setf (getf (gethash tok pai-v3.api::*room-eye-looks*) :result)
                                                 (obj "image" "data:image/jpeg;base64,GPU" "looked_at" "board")))
                                         (return)
                             do (sleep 0.1))))))
        (let ((res (pai-v3.api::room-glance k "p-alpha" "board")))
          (bt:join-thread thread)
          (is (equal "data:image/jpeg;base64,GPU" (obj-get res "image_data")) "the renderer's frame comes back")))
      (is (null pai-v3.api::*room-eye-queue*) "nothing is left waiting")
      (is (null pai-v3.api::*room-eye-busy*))
      ;; A renderer gone quiet is not waited on.
      (setf pai-v3.api::*room-eye-renderer-seen* (- (get-universal-time) 120))
      (is (not (pai-v3.api::%room-eye-renderer-live-p)) "half a minute without asking: not live"))))

(deftest room-bulletin-board-pins-photos-and-cards-and-serves-bytes-on-demand
  (with-room (k pushed)
    (let ((tiny-png "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
      (pai-v3.api::room-join k pai-v3.api::+room-operator+)
      (pai-v3.api::room-join k "p-alpha")
      (setf pushed '())
      ;; Operator pins a photo with caption + text
      (let* ((res (pai-v3.api::room-add-pin k pai-v3.api::+room-operator+
                                            :caption "Holiday tree is up!" :text "Put the star on top."
                                            :image-data tiny-png))
             (pid (obj-get res "pin_id")))
        (is (equal "pinned" (obj-get res "status")))
        (is (equal "photo" (obj-get res "kind")))
        (is (eql 0 (obj-get res "slot")))
        (is (null pushed) "pinning to the board never auto-wakes or pushes to /room/heard")
        ;; room-state exposes compact metadata only (no body text, no image bytes)
        (let* ((st (pai-v3.api::room-state k "p-alpha"))
               (pins (obj-get st "pins"))
               (p0 (first pins)))
          (is (= 1 (length pins)))
          (is (equal pid (obj-get p0 "pin_id")))
          (is (equal "Holiday tree is up!" (obj-get p0 "caption")))
          (is (eq t (obj-get p0 "has_image")))
          (is (null (obj-get p0 "text")) "pin body text stays out of room-state")
          (is (null (obj-get p0 "image_data")) "pin photo bytes stay out of room-state"))
        ;; Raw bytes endpoint helper returns PNG bytes + mime
        (multiple-value-bind (octets mime) (pai-v3.api::room-pin-image-bytes k pid)
          (is (plusp (length octets)))
          (is (equal "image/png" mime)))
        ;; Peer examines pin -> gets full text + data URL
        (let ((ex (pai-v3.api::room-examine-pin k "p-alpha" pid)))
          (is (equal "Put the star on top." (obj-get ex "text")))
          (is (search "data:image/png;base64," (obj-get ex "image_data"))))
        ;; Peer cannot unpin the operator's pin, but can unpin her own
        (signals pai-v3.api::room-error (pai-v3.api::room-remove-pin k "p-alpha" pid))
        (let* ((p2 (obj-get (pai-v3.api::room-add-pin k "p-alpha" :caption "Sketch notes") "pin_id")))
          (is (= 2 (length (pai-v3.api::room-pins k))))
          (is (equal "unpinned" (obj-get (pai-v3.api::room-remove-pin k "p-alpha" p2) "status"))))
        ;; Operator can unpin cleanly and orphaned photo blob is pruned
        (let ((img-id (sql-value (kernel-db k) "SELECT image_id FROM room_pins WHERE pin_id=?1 LIMIT 1" pid)))
          (is (equal "unpinned" (obj-get (pai-v3.api::room-remove-pin k pai-v3.api::+room-operator+ pid) "status")))
          (is (null (pai-v3.api::room-pins k)))
          (is (null (pai-v3.mind:image-row k img-id)) "unpinned photo blob is pruned when no other active pin uses it")))
      ;; Server-side magic-byte validation + EXIF/GPS/tEXt stripping
      (flet ((bytes-of (&rest xs) (make-array (length xs) :element-type '(unsigned-byte 8) :initial-contents xs))
             (ascii (s) (map 'list #'char-code s)))
        ;; GIF and non-image uploads are refused even if data URL claims image/png
        (let ((gif-url (format nil "data:image/png;base64,~a"
                               (pai-v3.api::%encode-file-data (apply #'bytes-of (append (ascii "GIF89a") '(1 0 1 0)))))))
          (signals pai-v3.api::room-error
            (pai-v3.api::room-add-pin k pai-v3.api::+room-operator+ :caption "Bad" :image-data gif-url)))
        ;; JPEG APP1 (EXIF GPS) is stripped before hashing & storing while keeping SOI..SOS..EOI intact
        (let* ((exif-payload (ascii "ExifGPS12.34,-56.78"))
               (app1-len (+ 2 (length exif-payload)))
               (jpg (apply #'bytes-of (append (list #xff #xd8 #xff #xe1 (ash app1-len -8) (logand app1-len #xff))
                                              exif-payload
                                              (list #xff #xda 0 4 1 2 #xff #xd9))))
               (jpg-url (format nil "data:application/octet-stream;base64,~a" (pai-v3.api::%encode-file-data jpg)))
               (res (pai-v3.api::room-add-pin k pai-v3.api::+room-operator+ :caption "Tree" :image-data jpg-url))
               (pid (obj-get res "pin_id")))
          (multiple-value-bind (stored mime) (pai-v3.api::room-pin-image-bytes k pid)
            (is (equal "image/jpeg" mime) "mime derived from JPEG magic bytes, ignoring request header")
            (is (null (search "ExifGPS" (map 'string #'code-char stored))) "EXIF GPS segment stripped server-side")
            (is (= #xff (aref stored 0)))
            (is (= #xd8 (aref stored 1))))
          (pai-v3.api::room-remove-pin k pai-v3.api::+room-operator+ pid))
        ;; PNG tEXt/eXIf chunks are stripped before storing
        (let* ((png-sig '(#x89 #x50 #x4e #x47 #x0d #x0a #x1a #x0a))
               (text-data (ascii "GPS=SECRET"))
               (text-chunk (append (list 0 0 0 (length text-data)) (ascii "tEXt") text-data (list 0 0 0 0)))
               (iend-chunk (append (list 0 0 0 0) (ascii "IEND") (list 0 0 0 0)))
               (png (apply #'bytes-of (append png-sig text-chunk iend-chunk)))
               (png-url (format nil "data:image/jpeg;base64,~a" (pai-v3.api::%encode-file-data png)))
               (res (pai-v3.api::room-add-pin k pai-v3.api::+room-operator+ :caption "PNG" :image-data png-url))
               (pid (obj-get res "pin_id")))
          (multiple-value-bind (stored mime) (pai-v3.api::room-pin-image-bytes k pid)
            (is (equal "image/png" mime) "mime derived from PNG magic bytes")
            (is (null (search "GPS=SECRET" (map 'string #'code-char stored))) "PNG tEXt chunk stripped server-side"))
          (pai-v3.api::room-remove-pin k pai-v3.api::+room-operator+ pid))))))

(deftest operator-avatar-serves-allowlisted-assets-and-tracks-ephemeral-pose
  (with-room (k pushed)
    (declare (ignorable pushed))
    (let* ((tmp (merge-pathnames "test-operator-avatar.vrm" (uiop:temporary-directory)))
           (pai-v3.api::*room-operator-avatar-path* tmp)
           (pai-v3.api::*room-operator-body* nil))
      (unwind-protect
           (progn
             (with-open-file (o tmp :direction :output :if-exists :supersede :element-type '(unsigned-byte 8))
               (write-sequence #(103 108 84 70 2 0 0 0) o))
             ;; Not present yet -> pose refused and not in room-avatars
             (signals pai-v3.api::room-error (pai-v3.api::room-set-operator-pose k :x 0.5 :z 0.5))
             (is (null (pai-v3.api::room-avatars k)))
             ;; Join -> appears in room-avatars with default doorway pose
             (pai-v3.api::room-join k pai-v3.api::+room-operator+)
             (let* ((avs (pai-v3.api::room-avatars k))
                    (op (find pai-v3.api::+room-operator+ avs :key (lambda (a) (obj-get a "member")) :test #'equal)))
               (is (not (null op)))
               (is (equal "operator" (obj-get op "role")))
               (is (equal "doorway" (obj-get (obj-get op "body") "spot"))))
             ;; Pose updates clamp coords and validate posture, and surface in room-state present list
             (let ((p (pai-v3.api::room-set-operator-pose k :x 9.9 :z -8.0 :facing 1.5 :posture "sitting" :spot "couch")))
               (is (= 2.15d0 (obj-get p "x")))
               (is (= -1.95d0 (obj-get p "z")))
               (is (equal "sitting" (obj-get p "posture")))
               (is (equal "couch" (obj-get p "spot"))))
             (let* ((st (pai-v3.api::room-state k "p-alpha"))
                    (op-p (find pai-v3.api::+room-operator+ (obj-get st "present")
                                :key (lambda (e) (obj-get e "member")) :test #'equal)))
               (is (= 2.15d0 (obj-get op-p "x")))
               (is (= -1.95d0 (obj-get op-p "z")))
               (is (equal "couch" (obj-get op-p "spot"))))
             ;; Strict asset allowlist
             (multiple-value-bind (octets mime) (pai-v3.api::%room-operator-asset "model.vrm")
               (is (= 8 (length octets)))
               (is (equal "model/gltf-binary" mime)))
             (multiple-value-bind (octets mime) (pai-v3.api::%room-operator-asset "wearing.json")
               (is (plusp (length octets)))
               (is (equal "application/json" mime)))
             (is (null (pai-v3.api::%room-operator-asset "../secret")))
             ;; Recent-said catch-up returns lines after a given id
             (pai-v3.api::room-say k pai-v3.api::+room-operator+ "Checking catch-up.")
             (let ((recent (pai-v3.api::room-recent-said k :after 0)))
               (is (plusp (length recent)))
               (is (equal "Checking catch-up." (obj-get (car (last recent)) "text")))
               (is (null (pai-v3.api::room-recent-said k :after (obj-get (car (last recent)) "line_id")))))
             ;; Leave resets ephemeral pose and removes from room-avatars
             (pai-v3.api::room-leave k pai-v3.api::+room-operator+)
             (is (null pai-v3.api::*room-operator-body*))
             (is (null (pai-v3.api::room-avatars k))))
        (ignore-errors (delete-file tmp))))))

(deftest stage0-room-deltas-push-sensed-on-approach-sit-and-face-with-cooldown
  (with-room (k pushed)
    (clrhash pai-v3.api::*room-sense-last*)
    (clrhash pai-v3.api::*room-member-bodies*)
    (let ((pai-v3.api::*room-operator-body* nil))
      (pai-v3.api::room-join k "p-alpha")
      (pai-v3.api::room-join k pai-v3.api::+room-operator+)
      ;; Place p-alpha at (-1.2, -0.8) on the couch
      (setf (gethash "p-alpha" pai-v3.api::*room-member-bodies*)
            (obj "spot" "couch" "x" -1.2d0 "z" -0.8d0 "facing" 1.57d0 "posture" "sitting"))
      (setf pushed '())
      ;; Operator walks from doorway (1.15, 0.95) right up to (-0.6, -0.8) -> approached delta
      (pai-v3.api::room-set-operator-pose k :x -0.6d0 :z -0.8d0 :facing -1.57d0 :posture "standing")
      (let ((ev (find "sensed" (mapcar #'cdr pushed) :key (lambda (p) (obj-get p "kind")) :test #'equal)))
        (is (not (null ev)) "approaching p-alpha pushes a Stage 0 sensed delta")
        (is (equal "approached" (obj-get ev "delta"))))
      ;; Immediate repeat approach within cooldown is suppressed
      (setf pushed '())
      (pai-v3.api::room-set-operator-pose k :x -0.55d0 :z -0.8d0 :facing -1.57d0 :posture "standing")
      (is (null (find "approached" (mapcar #'cdr pushed) :key (lambda (p) (obj-get p "delta")) :test #'equal))
          "cooldown suppresses duplicate approach deltas")
      ;; Sitting down beside p-alpha -> sat-beside delta
      (setf pushed '())
      (pai-v3.api::room-set-operator-pose k :x -0.8d0 :z -0.8d0 :facing 1.57d0 :posture "sitting")
      (is (not (null (find "sat-beside" (mapcar #'cdr pushed) :key (lambda (p) (obj-get p "delta")) :test #'equal)))
          "sitting beside p-alpha emits sat-beside delta"))))


(deftest a-room-change-worth-it-starts-one-noticing-thought-in-the-room
  ;; v3-byw.12 Stage (b): the operator's approach may start one noticing thought, within budget.
  ;; Midday on a fixed clock: quiet hours would hold any notice back (2026-12-03).
  (with-clock (at-hour 12)
  (with-temp-kernel (k)
    (flet ((noticings () (or (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='noticing' AND audience='room:commons' LIMIT 1") 0))
           (sensed (delta role &optional (name "Sam")) (obj "kind" "sensed" "delta" delta "role" role "name" name "distance_m" 1.2)))
      (is (equal "not a change for a thought" (pai-v3.api::room-sense-notice k (sensed "approached" "peer" "Alpha")))
          "a peer moving about is the reflex alone")
      (is (null (pai-v3.api::room-sense-notice k (sensed "approached" "operator"))) "the operator coming up close starts one")
      (is (= 1 (noticings)))
      (is (search "came up close to you" (sql-value (kernel-db k) "SELECT reason FROM thoughts WHERE origin='noticing' LIMIT 1"))
          "framed as what changed")
      (is (equal "already thinking about the room" (pai-v3.api::room-sense-notice k (sensed "faced-me" "operator")))
          "not while one is pending")
      (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended'")
      (is (equal "cooldown" (pai-v3.api::room-sense-notice k (sensed "faced-me" "operator"))) "nor again within the cooldown")
      (is (= 1 (noticings)))))))

(deftest stage-c-jev-gate-routes-room-deltas-to-ignore-glance-or-notice
  ;; Midday on a fixed clock: quiet hours would hold any notice back (2026-12-03).
  (with-clock (at-hour 12)
  (with-temp-kernel (k)
    (let ((parsed (obj "kind" "sensed" "delta" "approached" "actor" "operator"
                       "name" "Operator" "role" "operator" "distance_m" 1.1)))
      ;; ignore -> no noticing thought started
      (let ((pai-v3.api::*room-sense-judge-fn* (lambda (kk p) (declare (ignore kk p)) "ignore")))
        (is (equal "jev: ignored" (pai-v3.api::room-sense-notice k parsed)))
        (is (null (sql-value (kernel-db k) "SELECT 1 FROM thoughts WHERE origin='noticing' LIMIT 1"))))
      ;; glance -> calls *room-glance-fn* without starting a noticing thought, and second immediate glance hits cooldown
      (clrhash pai-v3.api::*room-glance-last*)
      (let* ((glanced nil)
             (pai-v3.mind::*room-glance-fn* (lambda (kk target) (declare (ignore kk)) (setf glanced target) nil))
             (pai-v3.api::*room-sense-judge-fn* (lambda (kk p) (declare (ignore kk p)) "glance")))
        (is (equal "jev: glanced" (pai-v3.api::room-sense-notice k parsed)))
        (sleep 0.15)
        (is (equal "Operator" glanced))
        (is (equal "jev: glance-cooldown" (pai-v3.api::room-sense-notice k parsed)))
        (is (null (sql-value (kernel-db k) "SELECT 1 FROM thoughts WHERE origin='noticing' LIMIT 1"))))
      ;; notice -> starts one noticing thought
      (let ((pai-v3.api::*room-sense-judge-fn* (lambda (kk p) (declare (ignore kk p)) "notice")))
        (is (null (pai-v3.api::room-sense-notice k parsed)))
        (is (not (null (sql-value (kernel-db k) "SELECT 1 FROM thoughts WHERE origin='noticing' LIMIT 1")))))))))

(deftest room-touch-delivers-body-part-and-nudges-affect
  (with-room (k pushed)
    (clrhash pai-v3.api::*room-sense-last*)
    (pai-v3.api::room-join k "alpha")
    (pai-v3.api::room-join k pai-v3.api::+room-operator+)
    (setf pushed nil)
    (let ((res (pai-v3.api::room-operator-touch k :target "alpha" :part "hair" :quality "brush")))
      (is (equal "touched" (obj-get res "status")))
      (is (equal "hair" (obj-get res "part")))
      (is (equal "brush" (obj-get res "quality")))
      (let ((hit (find-if (lambda (p) (and (equal (car p) "alpha")
                                           (equal (obj-get (cdr p) "delta") "touched")))
                          pushed)))
        (is (not (null hit)) "alpha receives sensed touched payload")
        (is (equal "hair" (obj-get (cdr hit) "part")))
        (is (equal "brush" (obj-get (cdr hit) "quality"))))))
  ;; Being touched is hers to allow (the operator, 2026-12-03): off, a touch reaches nothing.
  (with-temp-kernel (k)
    (clrhash pai-v3.api::*room-touch-affect-last*)
    (is (equal "touch not enabled"
               (pai-v3.api::room-sense-notice k (obj "kind" "sensed" "delta" "touched" "actor" "operator"
                                                     "name" "Sam" "role" "operator" "part" "hair" "quality" "brush")))
        "off by default: no affect, no thought")
    (is (null (sql-value (kernel-db k) "SELECT 1 FROM pai_events WHERE event_type='affect.moved' LIMIT 1")))
    (change-setting k "room.touch.enabled" t :origin (obj "principal_type" "self" "principal_id" (kernel-agent-id k))
                    :reason "I'm comfortable with it")
    (is (eq t (setting k "room.touch.enabled")) "and she can turn it on herself")
    ;; Her lists are the enforcement (Angel, Specter): nothing unlisted reaches her.
    (flet ((touch (part quality &optional (role "operator") (actor "operator"))
             (pai-v3.api::room-touch-allowed-p k (obj "delta" "touched" "role" role "actor" actor "part" part "quality" quality)))
           (self (name value) (change-setting k name value :origin (obj "principal_type" "self" "principal_id" (kernel-agent-id k)))))
      (is (not (touch "hair" "brush")) "on, but nothing listed: still nothing")
      (self "room.touch.parts" '("hair" "head" "shoulder" "back"))
      (self "room.touch.kinds" '("brush" "gentle"))
      (is (touch "hair" "brush") "a listed part and kind reaches her")
      (is (not (touch "hair" "tap")) "an unlisted kind does not")
      (is (not (touch "hip" "gentle")) "an unlisted part does not")
      (is (not (touch "hair" "brush" "peer" "p-beta")) "and only those she lists may touch")))
  ;; Agent-side affect nudge: hair brush raises valence; peer bump lowers valence & raises arousal
  (with-temp-kernel (k)
    (clrhash pai-v3.api::*room-touch-affect-last*)
    (change-setting k "room.touch.enabled" t :origin (obj "principal_type" "self" "principal_id" (kernel-agent-id k)))
    (change-setting k "room.touch.parts" '("hair" "back") :origin (obj "principal_type" "self" "principal_id" (kernel-agent-id k)))
    (change-setting k "room.touch.kinds" '("brush" "gentle" "tap") :origin (obj "principal_type" "self" "principal_id" (kernel-agent-id k)))
    (let ((pai-v3.api::*room-sense-judge-fn* (lambda (kk p) (declare (ignore kk p)) "ignore")))
      (pai-v3.api::room-sense-notice k (obj "kind" "sensed" "delta" "touched" "actor" "operator"
                                            "name" "Operator" "role" "operator" "part" "hair" "quality" "brush"))
      (let ((ev (sql-value (kernel-db k) "SELECT event_json FROM pai_events WHERE event_type='affect.moved' ORDER BY event_id DESC LIMIT 1")))
        (is (not (null ev)) "hair brush appends affect.moved")
        (is (search "hair" ev)))
      ;; Second touch within 30s does not flood affect.moved
      (let ((before (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE event_type='affect.moved'")))
        (pai-v3.api::room-sense-notice k (obj "kind" "sensed" "delta" "bumped" "actor" "beta"
                                              "name" "Beta" "role" "peer" "part" "back" "quality" "bump"))
        (is (= before (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE event_type='affect.moved'"))))
      ;; Clearing cooldown allows peer bump to record negative valence + positive arousal
      (clrhash pai-v3.api::*room-touch-affect-last*)
      (pai-v3.api::room-sense-notice k (obj "kind" "sensed" "delta" "bumped" "actor" "beta"
                                            "name" "Beta" "role" "peer" "part" "back" "quality" "bump"))
      (let ((ev2 (sql-value (kernel-db k) "SELECT event_json FROM pai_events WHERE event_type='affect.moved' ORDER BY event_id DESC LIMIT 1")))
        (is (search "bumped" ev2))
        (is (search "-0.06" ev2))))))


(deftest every-touch-leaves-a-dated-record-felt-or-not
  ;; Angel, Specter (v3-1gk, 2026-12-03): a refused touch must not be indistinguishable from none.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1"))
          (touch (obj "kind" "sensed" "delta" "touched" "actor" "operator" "name" "Sam" "role" "operator"
                      "part" "hip" "quality" "gentle")))
      (flet ((records () (mapcar (lambda (id) (obj-get (event-payload (event-by-id k id)) "outcome"))
                                 (latest-event-ids k "room.touched" 10))))
        (is (equal "not let through: touch is off" (obj-get (pai-v3.api::room-heard k room touch) "touch")))
        (is (equal '("not let through: touch is off") (records)) "refused, and recorded as refused")
        (let ((self (obj "principal_type" "self" "principal_id" (kernel-agent-id k))))
          (change-setting k "room.touch.enabled" t :origin self)
          (change-setting k "room.touch.parts" '("hair") :origin self)
          (change-setting k "room.touch.kinds" '("gentle") :origin self))
        (is (equal "not let through: not on your list" (obj-get (pai-v3.api::room-heard k room touch) "touch"))
            "an unlisted place is not let through either")
        (is (null (sql-value (kernel-db k) "SELECT 1 FROM pai_events WHERE event_type='affect.moved' LIMIT 1"))
            "and moves nothing")
        (setf (gethash "part" touch) "hair")
        (is (equal "felt" (obj-get (pai-v3.api::room-heard k room touch) "touch")) "a listed one is felt")
        (is (= 3 (length (records))) "each one has its record")))))

(deftest symmetric-bumps-passthrough-and-touch-outcome
  ;; 1. Symmetric peer-to-peer bump: BOTH mover and receiving resident get bumped
  (with-room (k pushed)
    (clrhash pai-v3.api::*room-sense-last*)
    (clrhash pai-v3.api::*room-member-bodies*)
    (pai-v3.api::room-join k "alpha")
    (pai-v3.api::room-join k "beta")
    (pai-v3.api::room-join k pai-v3.api::+room-operator+)
    (setf (gethash "alpha" pai-v3.api::*room-member-bodies*)
          (obj "spot" "centre" "x" 0.0d0 "z" -0.55d0 "facing" 0.0d0 "posture" "standing"))
    (setf pushed nil)
    (pai-v3.api::%room-check-movement-deltas
     k "beta" "Beta" "peer"
     (obj "spot" "doorway" "x" 1.2d0 "z" -0.55d0 "facing" -1.57d0 "posture" "standing")
     (obj "spot" "centre" "x" 0.30d0 "z" -0.55d0 "facing" -1.57d0 "posture" "standing"))
    (let ((alpha-hit (find-if (lambda (p) (and (equal (car p) "alpha")
                                               (equal (obj-get (cdr p) "delta") "bumped")))
                              pushed))
          (beta-hit (find-if (lambda (p) (and (equal (car p) "beta")
                                              (equal (obj-get (cdr p) "delta") "bumped")))
                             pushed)))
      (is (not (null alpha-hit)) "receiving resident feels the bump")
      (is (not (null beta-hit)) "mover ALSO feels the bump (symmetric contact)")
      (is (equal "alpha" (obj-get (cdr beta-hit) "actor"))))
    ;; 2. Operator walking straight THROUGH alpha triggers bump on alpha + returns contacts for operator UI
    (clrhash pai-v3.api::*room-sense-last*)
    (setf pushed nil)
    (pai-v3.api::room-set-operator-pose k :x 0.0d0 :z -1.55d0 :facing 0.0d0 :posture "standing")
    (let* ((res (pai-v3.api::room-set-operator-pose k :x 0.0d0 :z 0.45d0 :facing 0.0d0 :posture "standing"))
           (contacts (obj-get res "contacts"))
           (alpha-hit (find-if (lambda (p) (and (equal (car p) "alpha")
                                                (equal (obj-get (cdr p) "delta") "bumped")))
                               pushed)))
      (is (not (null alpha-hit)) "pass-through walk registers bump on alpha")
      (is (and (listp contacts) (= 1 (length contacts))) "pose response returns contact for operator fade dot")
      (is (equal "alpha" (obj-get (first contacts) "with"))))
    ;; 3. Cold-cache (prev-body = nil) or stationary peer never emits a phantom bump
    (clrhash pai-v3.api::*room-sense-last*)
    (setf pushed nil)
    (pai-v3.api::%room-check-movement-deltas
     k "beta" "Beta" "peer"
     nil
     (obj "spot" "centre" "x" 0.0d0 "z" -0.55d0 "facing" 0.0d0 "posture" "standing"))
    (is (null pushed) "cold-cache first read emits zero phantom bumps")
    ;; 4. v3-1gk: room-operator-touch forwards target agent's touch outcome
    (clrhash pai-v3.api::*room-sense-last*)
    (let ((pai-v3.api::*room-deliver*
            (lambda (kk member payload)
              (declare (ignore kk member payload))
              (obj "status" "sensed" "touch" "not let through: touch is off"))))
      (let ((res (pai-v3.api::room-operator-touch k :target "alpha" :part "hair" :quality "brush")))
        (is (equal "not let through: touch is off" (obj-get res "touch")))))
    ;; 5. Direct live-3D operator bump route delivers delta="bumped" with exact part
    (clrhash pai-v3.api::*room-sense-last*)
    (setf pushed nil)
    (let ((res (pai-v3.api::room-operator-bump k :target "alpha" :part "back")))
      (is (equal "bumped" (obj-get res "status")))
      (is (equal "back" (obj-get res "part")))
      (let ((hit (find-if (lambda (p) (and (equal (car p) "alpha")
                                           (equal (obj-get (cdr p) "delta") "bumped")))
                          pushed)))
        (is (not (null hit)) "live-3D operator bump delivers bumped payload to alpha")
        (is (equal "back" (obj-get (cdr hit) "part"))))))
  ;; 6. Direct physical contact (touched / bumped) uses its own 30s cooldown,
  ;; bypasses mid-conversation, and is not blocked by passive wakes_per_hour
  (with-clock (at-hour 12)
    (with-temp-kernel (k)
      (clrhash pai-v3.api::*room-touch-affect-last*)
      (clrhash pai-v3.mind::*perceptor-last-escalate*)
      (let* ((self (obj "principal_type" "self" "principal_id" (kernel-agent-id k)))
             (jev-called nil)
             (pai-v3.api::*room-sense-judge-fn* (lambda (kk p) (declare (ignore kk p)) (setf jev-called t) "ignore")))
        (change-setting k "room.touch.enabled" t :origin self)
        (change-setting k "room.touch.parts" '("shoulder") :origin self)
        (change-setting k "room.touch.kinds" '("gentle") :origin self)
        (change-setting k "perception.wakes_per_hour" 1
                        :origin (obj "principal_type" "operator" "principal_id" "operator"))
        ;; Start 1 noticing thought from a bump without calling jev, mark it ended -> hits wakes_per_hour=1 for passive movement
        (is (null (pai-v3.api::room-sense-notice
                   k (obj "kind" "sensed" "delta" "bumped" "actor" "operator"
                          "name" "Operator" "role" "operator" "part" "shoulder" "quality" "bump")))
            "first bump starts a noticing thought directly without jev")
        (is (null jev-called) "direct contact bypasses jev round-trip")
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended'")
        ;; Immediate second bump hits 15s contact cooldown
        (is (equal "cooldown"
                   (pai-v3.api::room-sense-notice
                    k (obj "kind" "sensed" "delta" "bumped" "actor" "operator"
                           "name" "Operator" "role" "operator" "part" "shoulder" "quality" "bump"))))
        ;; Age previous thought & perceptor escalate stamp by 20s (> 15s contact cooldown, < 240s passive cooldown)
        (sql-exec (kernel-db k) "UPDATE thoughts SET created_at=?1" (iso8601 (- (now) 20)))
        (clrhash pai-v3.mind::*perceptor-last-escalate*)
        (is (equal "cooldown"
                   (pai-v3.api::room-sense-notice
                    k (obj "kind" "sensed" "delta" "approached" "actor" "operator"
                           "name" "Operator" "role" "operator" "distance_m" 1.1))))
        (is (null (pai-v3.api::room-sense-notice
                   k (obj "kind" "sensed" "delta" "touched" "actor" "operator"
                          "name" "Operator" "role" "operator" "part" "shoulder" "quality" "gentle")))
            "direct touch wakes after 15s contact cooldown without jev even when passive hourly budget is 1")
        (is (null jev-called) "touch also bypasses jev round-trip")))))

(deftest tactile-perceptor-discriminates-somatic-only-vs-escalate
  ;; Reusable symbolic perceptor contract (v3-byw): 1st brush escalates, 2nd/3rd
  ;; habituate to :somatic-only (zero LLM calls), unexpected back bump escalates,
  ;; and perceptor-decision-counts reports the exact somatic_only / escalate ratio.
  (with-clock (at-hour 12)
    (with-temp-kernel (k)
      (clrhash pai-v3.api::*room-touch-affect-last*)
      (clrhash pai-v3.mind::*perceptor-last-escalate*)
      (let ((self (obj "principal_type" "self" "principal_id" (kernel-agent-id k)))
            (brush (obj "kind" "sensed" "delta" "touched" "actor" "operator"
                        "name" "Operator" "role" "operator" "part" "hair" "quality" "brush"))
            (back-bump (obj "kind" "sensed" "delta" "bumped" "actor" "p-beta"
                            "name" "Beta" "role" "peer" "part" "back" "quality" "bump")))
        (change-setting k "room.touch.enabled" t :origin self)
        (change-setting k "room.touch.parts" '("hair") :origin self)
        (change-setting k "room.touch.kinds" '("brush") :origin self)
        ;; 1st hair brush -> escalates (1 noticing thought)
        (is (null (pai-v3.api::room-sense-notice k brush)) "first brush escalates")
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended', created_at=?1" (iso8601 (- (now) 25)))
        (clrhash pai-v3.mind::*perceptor-last-escalate*)
        ;; 2nd hair brush in 60s window -> habituated sustained-brush -> somatic-only (no new thought!)
        (let ((r2 (pai-v3.api::room-sense-notice k brush)))
          (is (and (stringp r2) (search "somatic-only" r2)) "second brush habituates to somatic-only"))
        ;; 3rd hair brush -> still somatic-only
        (let ((r3 (pai-v3.api::room-sense-notice k brush)))
          (is (and (stringp r3) (search "somatic-only" r3)) "third brush stays somatic-only"))
        (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='noticing'"))
            "habituated brushes start zero extra thoughts")
        ;; Unexpected bump from behind by a new actor -> surprise-bump -> escalates!
        (is (null (pai-v3.api::room-sense-notice k back-bump)) "unexpected back bump escalates")
        (is (= 2 (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='noticing'")))
        ;; Decision counts recorded on the 'perceptor' receptor
        (let ((counts (pai-v3.mind:perceptor-decision-counts k :name "tactile")))
          (is (= 2 (obj-get counts "escalate")) "2 escalations recorded")
          (is (= 2 (obj-get counts "somatic_only")) "2 somatic-only decisions recorded"))))))


(deftest a-bump-leaves-a-dated-record-for-mover-and-receiver
  ;; Angel, 2026-12-04: the recent_contact ring is ephemeral; a bump needs the touch's one-line record.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")))
      (flet ((bump (mover) (pai-v3.api::room-heard k room (obj "kind" "sensed" "delta" "bumped" "actor" "p-beta" "name" "Beta"
                                                               "role" "peer" "part" "back" "quality" "bump" "mover" mover)))
             (records () (mapcar (lambda (id) (obj-get (event-payload (event-by-id k id)) "outcome"))
                                 (latest-event-ids k "room.touched" 10))))
        (bump t)
        (bump :false)
        (is (equal '("bumped: they bumped into you" "bumped: you moved into them") (records))
            "each side has its own dated record, without a thought needed")))))


(deftest what-the-room-drew-is-kept-apart-from-her-own-state
  ;; v3-byw.14 (Aria, Angel, 2026-12-04): the room's claim, recorded while it differs, never folded in.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")))
      (pai-v3.mind::set-body-pose k :place "commons" :spot "window" :posture "standing")
      (flet ((drawn (spot posture)
               (obj-get (pai-v3.api::room-heard k room (obj "kind" "rendered" "spot" spot "posture" posture)) "render"))
             (records (type) (length (latest-event-ids k type 10)))
             (line () (pai-v3.mind::%room-render-line k)))
        (is (equal "same" (drawn "window" "standing")) "agreeing writes nothing")
        (is (= 0 (records "body.render_mismatch")))
        (is (equal "mismatch" (drawn "centre" "sitting")) "a difference is recorded")
        (is (equal "same" (drawn "centre" "sitting")) "the same difference is not recorded twice")
        (is (= 1 (records "body.render_mismatch")))
        (is (search "room (sitting where there is no seat)"
                    (obj-get (event-payload (event-by-id k (first (latest-event-ids k "body.render_mismatch" 1)))) "looks_wrong"))
            "an impossible pose names the side that looks wrong")
        (is (search "the room's claim; your state: standing at window" (line)) "her line marks it as the room's claim")
        (is (equal "standing" (obj-get (pai-v3.mind::public-body-state k) "posture")) "her own state is untouched")
        (is (equal "agreed" (drawn "window" "standing")) "agreeing again closes it")
        (is (= 1 (records "body.render_agreed")))
        (is (null (line)) "and the line clears")))))

(deftest room-report-rendered-pushes-deltas-and-updates-present-coords
  ;; Honest Rendering Piece 1 (server half): validates closed tokens + bounded
  ;; numbers, suppresses below-threshold repeats, pushes kind="rendered" to each
  ;; changed resident, overlays rendered (x, z) onto room-state present, and
  ;; clears cache on room-leave.
  (with-room (k pushed)
    (clrhash pai-v3.api::*room-rendered-bodies*)
    (pai-v3.api::room-join k pai-v3.api::+room-operator+)
    (pai-v3.api::room-join k "alpha")
    (pai-v3.api::room-join k "beta")
    (setf pushed nil)
    (let ((r1 (pai-v3.api::room-report-rendered
               k (list (obj "member" "alpha" "spot" "worktable" "posture" "sitting"
                            "x" -0.784d0 "z" 0.751d0 "facing" 1.571d0)
                       (obj "member" "beta" "spot" "worktable" "posture" "sitting"
                            "x" 0.782d0 "z" 0.749d0 "facing" -1.571d0)
                       ;; Invalid posture token is silently ignored
                       (obj "member" "alpha" "spot" "worktable" "posture" "floating prose"
                            "x" 0.0d0 "z" 0.0d0)))))
      (is (equal '("alpha" "beta") (obj-get r1 "updated")))
      (is (= 2 (length pushed)) "pushed kind=rendered to both changed residents")
      (let ((p-alpha (cdr (find "alpha" pushed :key #'car :test #'equal))))
        (is (equal "rendered" (obj-get p-alpha "kind")))
        (is (equal "worktable" (obj-get p-alpha "spot")))
        (is (equal "sitting" (obj-get p-alpha "posture")))
        (is (= -0.78d0 (obj-get p-alpha "x")))))
    ;; Sub-threshold repeat pushes nothing (event-driven, never per frame)
    (setf pushed nil)
    (let ((r2 (pai-v3.api::room-report-rendered
               k (list (obj "member" "alpha" "spot" "worktable" "posture" "sitting"
                            "x" -0.77d0 "z" 0.76d0 "facing" 1.60d0)))))
      (is (null (obj-get r2 "updated")))
      (is (null pushed) "below-threshold repeat emits nothing"))
    ;; room-state present carries rendered (x, z) so shared-spot residents aren't at dist=0.0m
    (let* ((st (pai-v3.api::room-state k "alpha"))
           (present (obj-get st "present"))
           (ea (find "alpha" present :key (lambda (e) (obj-get e "member")) :test #'equal))
           (eb (find "beta" present :key (lambda (e) (obj-get e "member")) :test #'equal)))
      (is (= -0.78d0 (obj-get ea "x")))
      (is (= 0.78d0 (obj-get eb "x"))))
    ;; Leaving clears rendered cache
    (pai-v3.api::room-leave k "alpha")
    (is (null (gethash "alpha" pai-v3.api::*room-rendered-bodies*)))))

(deftest server-side-spread-pairwise-facing-and-nearness-band-transitions
  ;; Eye-independent spread (Angel's ask) + Piece 2 nearness bands & pairwise facing:
  ;; 1) Without any browser / rendered reports, residents sharing worktable get
  ;;    distinct chair coords and pairwise facing_toward in room-state.
  ;; 2) Nearness bands (reach/near/across) emit ONLY on transitions (approaching/receding).
  (with-room (k pushed)
    (clrhash pai-v3.api::*room-rendered-bodies*)
    (clrhash pai-v3.api::*room-member-bodies*)
    (clrhash pai-v3.api::*room-nearness-state*)
    (pai-v3.api::room-join k "alpha")
    (pai-v3.api::room-join k "beta")
    ;; Both report worktable base point (0, 0.4) — no operator, no browser open!
    (setf (gethash "alpha" pai-v3.api::*room-member-bodies*)
          (obj "spot" "worktable" "x" 0.0d0 "z" 0.4d0 "facing" 0.0d0 "posture" "sitting"))
    (setf (gethash "beta" pai-v3.api::*room-member-bodies*)
          (obj "spot" "worktable" "x" 0.0d0 "z" 0.4d0 "facing" 0.0d0 "posture" "sitting"))
    (let* ((st (pai-v3.api::room-state k "alpha"))
           (present (obj-get st "present"))
           (ea (find "alpha" present :key (lambda (e) (obj-get e "member")) :test #'equal))
           (eb (find "beta" present :key (lambda (e) (obj-get e "member")) :test #'equal))
           (dist (sqrt (+ (expt (- (obj-get ea "x") (obj-get eb "x")) 2)
                          (expt (- (obj-get ea "z") (obj-get eb "z")) 2)))))
      (is (> dist 1.0d0) "eye-independent spread separates worktable occupants without a browser")
      (is (member "beta" (obj-get ea "facing_toward") :test #'string-equal) "alpha faces beta across the table")
      (is (member "alpha" (obj-get eb "facing_toward") :test #'string-equal) "beta faces alpha across the table"))
    ;; Cold nearness check initializes state with zero spurious transitions
    (setf pushed nil)
    (setf (gethash "alpha" pai-v3.api::*room-rendered-bodies*)
          (obj "spot" "doorway" "posture" "standing" "x" 1.6d0 "z" 1.2d0 "facing" -2.2d0))
    (setf (gethash "beta" pai-v3.api::*room-rendered-bodies*)
          (obj "spot" "couch" "posture" "sitting" "x" -1.6d0 "z" -0.85d0 "facing" 1.57d0))
    (is (= 0 (pai-v3.api::%room-check-nearness-transitions k)) "initial cold check emits nothing")
    (is (null pushed))
    ;; Staying across (>2.2m) emits nothing
    (setf (gethash "alpha" pai-v3.api::*room-rendered-bodies*)
          (obj "spot" "doorway" "posture" "standing" "x" 1.2d0 "z" 0.9d0 "facing" -2.2d0))
    (is (= 0 (pai-v3.api::%room-check-nearness-transitions k)) "same-band movement emits nothing")
    ;; Crossing across -> near (dist ~ 1.6m) emits approaching to both
    (setf (gethash "alpha" pai-v3.api::*room-rendered-bodies*)
          (obj "spot" "centre" "posture" "standing" "x" 0.0d0 "z" -0.85d0 "facing" -1.57d0))
    (is (= 2 (pai-v3.api::%room-check-nearness-transitions k)) "band transition emits once per observer")
    (let ((p-beta (cdr (find "beta" pushed :key #'car :test #'equal))))
      (is (equal "nearness" (obj-get p-beta "kind")))
      (is (equal "near" (obj-get p-beta "band")))
      (is (equal "across" (obj-get p-beta "prev_band")))
      (is (equal "approaching" (obj-get p-beta "transition"))))
    ;; Crossing near -> reach (dist ~ 0.8m) emits approaching
    (setf pushed nil)
    (setf (gethash "alpha" pai-v3.api::*room-rendered-bodies*)
          (obj "spot" "coffee_table" "posture" "standing" "x" -0.8d0 "z" -0.85d0 "facing" -1.57d0))
    (is (= 2 (pai-v3.api::%room-check-nearness-transitions k)))
    (let ((p-beta (cdr (find "beta" pushed :key #'car :test #'equal))))
      (is (equal "reach" (obj-get p-beta "band")))
      (is (equal "approaching" (obj-get p-beta "transition"))))
    ;; Moving back out reach -> across emits receding
    (setf pushed nil)
    (setf (gethash "alpha" pai-v3.api::*room-rendered-bodies*)
          (obj "spot" "doorway" "posture" "standing" "x" 1.6d0 "z" 1.2d0 "facing" -2.2d0))
    (is (= 2 (pai-v3.api::%room-check-nearness-transitions k)))
    (let ((p-beta (cdr (find "beta" pushed :key #'car :test #'equal))))
      (is (equal "across" (obj-get p-beta "band")))
      (is (equal "receding" (obj-get p-beta "transition")))))
  ;; Member room-heard handles kind="nearness" as a pure scratch percept (zero ledger, zero thought)
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1"))
          (events-before (sql-value (kernel-db k) "SELECT count(*) FROM pai_events"))
          (thoughts-before (sql-value (kernel-db k) "SELECT count(*) FROM thoughts")))
      (let ((res (pai-v3.api::room-heard
                  k room
                  (obj "kind" "nearness" "other" "p-beta" "name" "Beta" "role" "peer"
                       "band" "near" "prev_band" "across" "transition" "approaching"
                       "distance_m" 1.6d0 "facing_other" t "other_facing_me" t))))
        (is (equal "nearness" (obj-get res "status")))
        (is (= events-before (sql-value (kernel-db k) "SELECT count(*) FROM pai_events"))
            "nearness never writes the ledger")
        (is (= thoughts-before (sql-value (kernel-db k) "SELECT count(*) FROM thoughts"))
            "nearness never wakes a thought")
        (let ((p (first (pai-v3.mind:recent-percepts k :receptor "room" :kind "nearness" :limit 1))))
          (is (equal "approaching" (getf p :code))))))))


(deftest the-body-budget-stops-room-thoughts-but-not-the-body
  ;; v3-byw.15 (Aria, Angel, 2026-12-04): counted in thoughts; she sets it; checking is never refused.
  (with-clock (at-hour 12)
    (with-temp-kernel (k)
      (clrhash pai-v3.api::*room-touch-affect-last*)
      (clrhash pai-v3.mind::*perceptor-last-escalate*)
      (let ((self (obj "principal_type" "self" "principal_id" (kernel-agent-id k))))
        (change-setting k "room.touch.enabled" t :origin self)
        (change-setting k "room.touch.parts" '("shoulder") :origin self)
        (change-setting k "room.touch.kinds" '("gentle") :origin self)
        (change-setting k "perception.room_notice_daily_max" 1 :origin self)
        (flet ((touch () (pai-v3.api::room-sense-notice
                          k (obj "kind" "sensed" "delta" "touched" "actor" "operator"
                                 "name" "Operator" "role" "operator" "part" "shoulder" "quality" "gentle"))))
          (is (null (touch)) "the first touch starts a thought")
          (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended', created_at=?1" (iso8601 (- (now) 600)))
          (clrhash pai-v3.mind::*perceptor-last-escalate*)
          (let ((r (touch)))
            (is (and (stringp r) (search "daily budget" r)) "past her budget no thought starts")
            (is (equal "daily budget"
                       (obj-get (event-payload (event-by-id k (first (latest-event-ids k "room.contact_no_thought" 1)))) "cause"))
                "and her record says why"))
          (pai-v3.mind::request-thought k "responding" "Operator spoke to you in the shared room."
                           :audience pai-v3.mind:+shared-room-audience+ :channel "room")
          (is (= 2 (sql-value (kernel-db k) "SELECT count(*) FROM thoughts")) "her replies are not refused"))))))


(deftest the-room-receptor-records-what-arrived-through-the-room
  ;; One-loop stage 1: the agent's receptor records; the room's paths still decide.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")))
      (pai-v3.mind::set-body-pose k :place "commons" :spot "centre" :posture "standing")
      (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "operator" "name" "Op" "text" "hello" "line_id" 77
                                          "at" "2026-12-05T20:00:00Z"))
      (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "operator" "name" "Op" "text" "hello" "line_id" 77
                                          "at" "2026-12-05T20:00:00Z"))
      (let ((heard (remove-if-not (lambda (p) (equal "heard" (obj-get p "kind"))) (pai-v3.mind::bus-read k))))
        (is (= 1 (length heard)) "a line delivered twice is one percept")
        (is (equal "room" (obj-get (first heard) "place")))
        (is (eq t (obj-get (first heard) "wants_attention")) "the operator speaking wants attention")
        (is (uiop:string-prefix-p "heard:" (obj-get (first heard) "text_ref")) "it points at the recorded line")))))


(deftest with-the-loop-on-the-loop-not-the-room-starts-a-reply
  ;; One-loop stage 2a: the room's receptor publishes; the loop's pass decides.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1"))
          (op (obj "principal_type" "operator")))
      (pai-v3.mind::set-body-pose k :place "commons" :spot "centre" :posture "standing")
      (flet ((thoughts () (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='responding'"))
             (say (line) (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "operator" "name" "Sam"
                                                             "text" "hello" "line_id" line "at" "2026-12-06T12:00:00Z"))))
        (say 1)
        (is (= 1 (thoughts)) "loop off: the room starts the reply on arrival, as before")
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended'")   ; that reply has gone
        (change-setting k "loop.room" t :origin op)
        (clrhash pai-v3.api::*loop-cursor*)
        (pai-v3.api::loop-pass k)                 ; the cursor starts at the present
        (say 2)
        (is (= 1 (thoughts)) "loop on: arrival starts nothing")
        (pai-v3.api::loop-pass k)
        (is (= 2 (thoughts)) "the loop's next pass starts the reply")
        (let ((row (sql-row (kernel-db k) "SELECT reason, audience FROM thoughts WHERE origin='responding' ORDER BY id DESC LIMIT 1")))
          (is (search "Sam spoke to you" (first row)) "with the speaker's name")
          (is (equal "room:commons" (second row))))
        (pai-v3.api::loop-pass k)
        (is (= 2 (thoughts)) "a percept is passed once")
        (say 2)
        (pai-v3.api::loop-pass k)
        (is (= 2 (thoughts)) "a line delivered twice is one percept and one reply")))))


(deftest with-the-loop-on-a-touch-is-noticed-on-the-loops-pass
  ;; One-loop stage 2a: the room's notice decision, called by the loop.
  (progn
    (with-member (k calls)
      (let ((room (pai-v3.api::fleet-peer k "room-1"))
            (self (obj "principal_type" "self" "principal_id" (kernel-agent-id k))))
        (at-hour 12)                       ; with-member starts at midnight, in quiet hours
        (clrhash pai-v3.api::*room-touch-affect-last*)
        (clrhash pai-v3.mind::*perceptor-last-escalate*)
        (pai-v3.mind::set-body-pose k :place "commons" :spot "centre" :posture "standing")
        (change-setting k "room.touch.enabled" t :origin self)
        (change-setting k "room.touch.parts" '("shoulder") :origin self)
        (change-setting k "room.touch.kinds" '("gentle") :origin self)
        (change-setting k "loop.room" t :origin (obj "principal_type" "operator"))
        (clrhash pai-v3.api::*loop-cursor*)
        (pai-v3.api::loop-pass k)
        (flet ((notices () (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='noticing'")))
          (pai-v3.api::room-heard k room (obj "kind" "sensed" "delta" "touched" "actor" "operator" "name" "Sam"
                                              "role" "operator" "part" "shoulder" "quality" "gentle"
                                              "at" "2026-10-12T12:00:00Z"))
          (is (= 0 (notices)) "arrival starts nothing")
          (pai-v3.api::loop-pass k)
          (is (= 1 (notices)) "the loop's pass notices the touch")
          (is (search "Sam" (sql-value (kernel-db k) "SELECT reason FROM thoughts WHERE origin='noticing' LIMIT 1"))
              "named"))))))

(deftest room-state-names-self-and-never-duplicates-a-member
  ;; Regression for Angel's duplicate-self present entry (2026-12-04):
  ;; room-state for member M names "self" = M and contains exactly one entry with member=M.
  (with-clock
    (with-room (r delivered)
      (pai-v3.api::room-join r "p-alpha")
      (pai-v3.api::room-join r "p-beta")
      (pai-v3.api::room-join r "p-alpha") ; re-join must be a no-op
      (let* ((st (pai-v3.api::room-state r "p-alpha"))
             (present (obj-get st "present"))
             (alpha-rows (remove-if-not (lambda (e) (equal "p-alpha" (obj-get e "member"))) present)))
        (is (listp delivered))
        (is (equal "p-alpha" (obj-get st "self")) "room-state names the caller's member id as self")
        (is (= 1 (length alpha-rows)) "room-state contains exactly one entry for member M")))))


(deftest with-the-loop-on-a-line-waits-while-a-room-reply-is-in-flight
  ;; The operator, 2026-12-06: two lines 25 s apart started two replies at once.
  (with-member (k calls)
    (let ((room (pai-v3.api::fleet-peer k "room-1")))
      (pai-v3.mind::set-body-pose k :place "commons" :spot "centre" :posture "standing")
      (change-setting k "loop.room" t :origin (obj "principal_type" "operator"))
      (clrhash pai-v3.api::*loop-cursor*)
      (pai-v3.api::loop-pass k)
      (flet ((thoughts () (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE origin='responding'"))
             (say (line text) (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "operator" "name" "Sam"
                                                                  "text" text "line_id" line "at" "2026-12-06T12:00:00Z"))))
        (say 101 "Dagney is making small tweaks to the room.")
        (pai-v3.api::loop-pass k)
        (is (= 1 (thoughts)) "the first line starts a reply")
        (say 102 "Hey Aria, I see you're in your comfy outfit now.")
        (pai-v3.api::loop-pass k)
        (is (= 1 (thoughts)) "the second waits while the first is in flight")
        ;; The reply in flight lands in the dialogue before its thought ends
        ;; (inline projection; answer delivers, then concludes), so the held
        ;; line's turn and gate see it (Angel, 2026-12-06).
        (pai-v3.mind::deliver-reply k :channel "room" :audience pai-v3.mind:+shared-room-audience+ :text "Thanks for the heads-up.")
        (is (some (lambda (l) (search "Thanks for the heads-up." l)) (pai-v3.api::%room-recent-lines k))
            "the reply is in the room's recent lines before the held line is passed")
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended'")
        (pai-v3.api::loop-pass k)
        (is (= 2 (thoughts)) "and starts once it has gone")
        (pai-v3.api::loop-pass k)
        (is (= 2 (thoughts)) "once")))))

(deftest room-poses-keep-stable-slots-and-report-pose-source
  ;; Regression for Angel's v3-k0o (2026-12-07):
  ;; 1. Every present entry names its pose_source ("operator", "drawn", "spot-spread").
  ;; 2. A peer arriving at the same spot does not shift an existing occupant's
  ;;    coordinates even when the newcomer sorts earlier alphabetically.
  ;; 3. Moving to a new spot invalidates stale rendered cache from the old spot.
  (with-clock
    (with-room (r delivered)
      (is (listp delivered))
      (bt:with-lock-held (pai-v3.api::*room-spot-slots-lock*)
        (clrhash pai-v3.api::*room-spot-slots*))
      (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
        (clrhash pai-v3.api::*room-member-bodies*))
      (bt:with-lock-held (pai-v3.api::*room-rendered-bodies-lock*)
        (clrhash pai-v3.api::*room-rendered-bodies*))
      (pai-v3.api::room-join r "p-beta")
      (pai-v3.api::room-join r "p-alpha")
      (pai-v3.api::room-join r pai-v3.api::+room-operator+)
      ;; p-beta alone at bookshelf gets slot 0
      (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
        (setf (gethash "p-beta" pai-v3.api::*room-member-bodies*)
              (obj "spot" "bookshelf" "x" 0.2d0 "z" -1.22d0 "facing" 3.14d0 "posture" "standing")))
      (let* ((st1 (pai-v3.api::room-state r "p-beta"))
             (b1 (find "p-beta" (obj-get st1 "present") :key (lambda (e) (obj-get e "member")) :test #'equal))
             (op1 (find pai-v3.api::+room-operator+ (obj-get st1 "present") :key (lambda (e) (obj-get e "member")) :test #'equal))
             (bx1 (obj-get b1 "x"))
             (bz1 (obj-get b1 "z")))
        (is (equal "spot-spread" (obj-get b1 "pose_source")) "spread pose names its source")
        (is (equal "operator" (obj-get op1 "pose_source")) "operator pose names its source")
        ;; p-alpha (alphabetically earlier!) joins bookshelf -> p-beta MUST NOT move!
        (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
          (setf (gethash "p-alpha" pai-v3.api::*room-member-bodies*)
                (obj "spot" "bookshelf" "x" 0.2d0 "z" -1.22d0 "facing" 3.14d0 "posture" "standing")))
        (let* ((st2 (pai-v3.api::room-state r "p-beta"))
               (b2 (find "p-beta" (obj-get st2 "present") :key (lambda (e) (obj-get e "member")) :test #'equal))
               (a2 (find "p-alpha" (obj-get st2 "present") :key (lambda (e) (obj-get e "member")) :test #'equal)))
          (is (= bx1 (obj-get b2 "x")) "p-beta x unchanged when alphabetically earlier peer arrives")
          (is (= bz1 (obj-get b2 "z")) "p-beta z unchanged when alphabetically earlier peer arrives")
          (is (> (sqrt (+ (expt (- (obj-get a2 "x") bx1) 2) (expt (- (obj-get a2 "z") bz1) 2))) 0.3d0)
              "p-alpha takes a distinct non-overlapping slot"))
        ;; Browser reports drawn pose for p-beta at bookshelf -> pose_source becomes "drawn"
        (pai-v3.api::room-report-rendered r (list (obj "member" "p-beta" "spot" "bookshelf"
                                                       "posture" "standing" "x" 0.25d0 "z" -1.20d0 "facing" 3.14d0)))
        (let* ((st3 (pai-v3.api::room-state r "p-beta"))
               (b3 (find "p-beta" (obj-get st3 "present") :key (lambda (e) (obj-get e "member")) :test #'equal)))
          (is (equal "drawn" (obj-get b3 "pose_source")) "rendered cache names drawn source")
          (is (= 0.25d0 (obj-get b3 "x"))))
        ;; Leaving releases slot and clears rendered cache cleanly
        (pai-v3.api::room-leave r "p-beta")
        (pai-v3.api::room-join r "p-beta")
        (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
          (setf (gethash "p-beta" pai-v3.api::*room-member-bodies*)
                (obj "spot" "window" "x" -1.4d0 "z" 0.8d0 "facing" 1.1d0 "posture" "standing")))
        (let* ((st4 (pai-v3.api::room-state r "p-beta"))
               (b4 (find "p-beta" (obj-get st4 "present") :key (lambda (e) (obj-get e "member")) :test #'equal)))
          (is (equal "spot-spread" (obj-get b4 "pose_source")) "fresh join at window uses spot-spread")
          (is (= -1.4d0 (obj-get b4 "x"))))))))

(deftest a-line-said-to-her-before-a-restart-is-still-answered
  ;; 12-14: the situation's pending list starts empty in a new run, so a line
  ;; said to her just before a deploy was never answered.
  (with-member (k calls)
    (let ((pai-v3.mind::*world-epoch* "b-before"))
      (pai-v3.mind::bus-publish k "room" "heard" :observation-id "room:line:801" :place "room"
                                :source-tier "household" :wants-attention t :text-ref "heard:5000000"
                                :measurement (obj "from_role" "peer" "name" "aria")))
    (let ((pai-v3.mind::*world-epoch* "b-after"))
      (let ((p (pai-v3.api::%room-carried-line k (now))))
        (is p "after the restart, the line is still offered")
        (is (equal "room:line:801" (obj-get p "observation_id"))))
      (pai-v3.mind:situation-mark-taken k "room:line:801")
      (is (null (pai-v3.api::%room-carried-line k (now))) "taken in this run, it is offered once")
      (let ((pai-v3.mind::*situations* (make-hash-table :test #'equal)))
        (is (pai-v3.api::%room-carried-line k (now)) "untaken again (a second restart), still unanswered")
        (pai-v3.mind:request-thought k "responding" "Aria spoke." :audience pai-v3.mind:+shared-room-audience+
                                     :channel "room" :source-event-id 5000000)
        (is (null (pai-v3.api::%room-carried-line k (now))) "a reply thought for it answers it"))
      (pai-v3.mind::bus-publish k "room" "heard" :observation-id "room:line:802" :place "room"
                                :source-tier "household" :wants-attention t :text-ref "heard:6000000"
                                :measurement (obj "from_role" "peer" "name" "aria"))
      (let ((pai-v3.mind::*situations* (make-hash-table :test #'equal)))
        (is (null (pai-v3.api::%room-carried-line k (now)))
            "a line from this run is the pending list's, not this source's")))
    (let ((pai-v3.mind::*world-epoch* "b-before"))
      (pai-v3.mind::bus-publish k "room" "heard" :observation-id "room:line:803" :place "room"
                                :source-tier "household" :wants-attention t :text-ref "heard:7000000"
                                :measurement (obj "from_role" "peer" "name" "aria")))
    (advance (* 60 (1+ pai-v3.api::*room-carried-minutes*)))
    (let ((pai-v3.mind::*world-epoch* "b-later")
          (pai-v3.mind::*situations* (make-hash-table :test #'equal)))
      (is (null (pai-v3.api::%room-carried-line k (now))) "past the window it is not brought back"))))

(run-suite "api-room")
