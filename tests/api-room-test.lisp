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
             ;; room-heard records distinct peer-cap-reached kind when cap trips
             (let ((room (pai-v3.api::fleet-peer k "room-1")))
               (pai-v3.mind:set-body-pose k :place "commons" :spot "worktable")
               (pai-v3.api::room-heard k room (obj "kind" "said" "speaker" "p-beta" "name" "Beta" "text" "One more?" "at" (now-iso8601)))
               (is (equal "peer-cap-reached" (sql-value (kernel-db k) "SELECT kind FROM room_quiet_log ORDER BY id DESC LIMIT 1"))))
             (advance 700)
             (is (pai-v3.api::room-gate k "Beta" "Still there?") "the cap clears with time")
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

(run-suite "api-room")
