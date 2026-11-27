(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.api)

;;; Noticing change (bead v3-wsd). Fixes and calendar events are what the
;;; phone and the calendar poll would supply; the geocoder answers from a table.

(defparameter *ori-operator* (obj "principal_type" "operator"))

(defmacro with-orienting ((k &key (senses ''("location" "calendar"))) &body body)
  `(with-clock
     (with-temp-kernel (,k)
       (at-hour 15)
       (clrhash pai-v3.api::*location-pending*) (clrhash pai-v3.api::*location-last-fix*)
       (change-setting ,k "time.zone" "America/New_York" :origin *ori-operator*)
       (change-setting ,k "senses.attend" ,senses :origin *ori-operator*)
       (change-setting ,k "location.places" (list (obj "name" "Mom's" "lat" 10.0 "lon" 21.0 "radius_m" 200)) :origin *ori-operator*)
       (let ((pai-v3.api::*geocoded* nil)
             (pai-v3.mind::*http-get* (lambda (url headers) (declare (ignore url headers))
                                        (values "{\"address\":{\"road\":\"King Street\",\"city\":\"Toronto\"}}" 200 "application/json" nil))))
         ,@body))))

(defun fix (k lat lon &optional speed)
  (pai-v3.api::record-location k lat lon :speed-kmh speed :fixed-at (now-iso8601)))

(defun noticings (k)
  (mapcar #'second (sql-rows (kernel-db k) "SELECT id,reason FROM thoughts WHERE origin=?1 ORDER BY id LIMIT 50" "noticing")))

(deftest a-place-counts-once-it-holds-and-a-red-light-starts-nothing
  (with-orienting (k)
    (fix k 10.7d0 20.4d0)                         ; where things stand: no thought
    (is (null (noticings k)))
    (fix k 10.71d0 20.4d0 80) (advance 60)        ; driving: two fixes in a row
    (fix k 10.72d0 20.4d0 80)
    (is (= 1 (length (noticings k))) "started driving")
    (is (search "started driving" (first (noticings k))))
    (advance 60) (fix k 10.73d0 20.4d0 0)          ; a red light
    (advance 60) (fix k 10.74d0 20.4d0 70)
    (is (= 1 (length (noticings k))) "a stop shorter than the dwell is nothing")
    (advance 60) (fix k 10.0001d0 21.0d0 0)        ; arrives at Mom's and stays
    (advance 200) (fix k 10.0001d0 21.0d0 0)
    (is (= 2 (length (noticings k))))
    (let ((r (second (noticings k))))
      (is (search "stopped driving and is at Mom's" r))
      (is (search "Say it as an assumption" r))
      (is (search "what I chose not to do and why" r)))))

(deftest two-fixes-at-a-red-light-are-not-an-arrival
  ;; Angel, v3-3jq, 2026-11-26: two stopped fixes at an unnamed light read as
  ;; "stopped driving and is at <street>" while he was still minutes out.
  (with-orienting (k)
    (fix k 10.7d0 20.4d0)
    (fix k 10.71d0 20.4d0 80) (advance 60) (fix k 10.72d0 20.4d0 80)
    (is (= 1 (length (noticings k))))
    (advance 30) (fix k 10.73d0 20.4d0 0) (advance 30) (fix k 10.73d0 20.4d0 0)
    (is (= 1 (length (noticings k))) "two fixes at a light, under the dwell: nothing")
    (advance 30) (fix k 10.74d0 20.4d0 70)
    (advance 60) (fix k 10.0001d0 21.0d0 0) (advance 30) (fix k 10.0001d0 21.0d0 0)
    (is (= 2 (length (noticings k))) "a named place still counts on two fixes")
    (is (search "stopped driving and is at Mom's" (second (noticings k))))))

(deftest a-drive-from-an-old-fix-does-not-say-leaving
  ;; Angel, v3-3jq: 'home' was five hours old when the drive home began.
  (with-orienting (k)
    (fix k 10.0001d0 21.0d0)                       ; at Mom's
    (advance (* 5 3600))
    (fix k 10.71d0 20.4d0 80) (advance 60) (fix k 10.72d0 20.4d0 80)
    (let ((r (first (noticings k))))
      (is (search "is driving (about 80 km/h), now near" r) r)
      (is (search "too long ago" r))
      (is (not (search "leaving" r)))))
  (with-orienting (k)
    (fix k 10.0001d0 21.0d0) (advance 300) (fix k 10.0001d0 21.0d0)
    (advance 120)
    (fix k 10.71d0 20.4d0 80) (advance 60) (fix k 10.72d0 20.4d0 80)
    (is (search "started driving (about 80 km/h), leaving Mom's" (first (noticings k))) "a fresh fix there still says leaving")))

(deftest a-watched-for-change-stands-out-and-repeats-surprise-less
  (with-orienting (k)
    (let ((watch (pai-v3.mind::tool-run (gethash "watch_for" pai-v3.mind::*tools*))))
      (let ((r (funcall watch k nil (obj "action" "set" "what" "arriving at Mom's" "why" "pin it"))))
        (is (search "Watching for" r))
        (is (search "Senses I attend: location" r) "it says which senses can bring the change"))
      (is (search "default 24" (pai-v3.mind::tool-doc (gethash "watch_for" pai-v3.mind::*tools*)))
          "the description is there")
      (is (search "no reminders" (pai-v3.mind::tool-doc (gethash "watch_for" pai-v3.mind::*tools*)))
          "and says a watch, not a reminder, is how to act on an arrival")
      (change-setting k "orienting.threshold" 2 :origin *ori-operator*)   ; nothing unwatched can reach it
      ;; Fixes ten minutes apart: no speed is worked out from a jump between them.
      (fix k 10.7d0 20.4d0)
      (advance 700) (fix k 10.0001d0 21.0d0) (advance 200) (fix k 10.0001d0 21.0d0)
      (is (= 1 (length (noticings k))) "a watched change reaches me whatever the threshold")
      (is (search "I was watching for this: arriving at Mom's (pin it)" (first (noticings k))))
      (change-setting k "orienting.threshold" 0.45d0 :origin *ori-operator*)
      (let ((first-surprise (sql-value (kernel-db k) "SELECT max(event_id) FROM sense_changes LIMIT 1")))
        (declare (ignore first-surprise))
        (dotimes (i 3)
          (advance 700) (fix k 10.7d0 20.4d0) (advance 200) (fix k 10.7d0 20.4d0)
          (advance 700) (fix k 10.0001d0 21.0d0) (advance 200) (fix k 10.0001d0 21.0d0))
        (is (search "seen 3 times in the last month"
                    (car (last (noticings k)))) "habituation is stated")))))

(deftest a-sense-not-attended-notices-nothing
  (with-orienting (k :senses '())
    (fix k 10.7d0 20.4d0) (advance 60) (fix k 10.71d0 20.4d0 80) (advance 60) (fix k 10.72d0 20.4d0 80)
    (is (null (noticings k)))
    (is (= 0 (sql-value (kernel-db k) "SELECT count(*) FROM sense_changes LIMIT 1")))))

(deftest a-near-calendar-change-is-noticed-and-a-far-one-is-not
  (with-orienting (k)
    (pai-v3.api::sense-calendar-change k "new" "Dentist" (iso8601 (+ (now) 7200)))
    (pai-v3.api::sense-calendar-change k "new" "Next week" (iso8601 (+ (now) (* 7 86400))))
    (is (= 1 (length (noticings k))))
    (is (search "a new event in the next few hours: Dentist" (first (noticings k))))))

(deftest standing-carried-condition-fires-on-arrival-without-a-reminder
  ;; Bead v3-km4: a standing intention held in carried_items with a condition
  ;; ("when I see the operator at Mom's, message them") fires unprompted on
  ;; arrival without a scheduled reminder or a 24h watch_for.
  (with-orienting (k)
    (carry-add k :what "Message the operator when they arrive at Mom's"
                 :why "Standing arrival check"
                 :condition "when I see the operator at Mom's, message them"
                 :by "operator")
    (change-setting k "orienting.threshold" 2 :origin *ori-operator*) ; ordinary changes blocked
    (fix k 10.7d0 20.4d0)
    (advance 700) (fix k 10.0001d0 21.0d0) (advance 200) (fix k 10.0001d0 21.0d0)
    (is (= 1 (length (noticings k))) "standing carried condition bypassed threshold and fired unprompted")
    (is (search "Standing intention I am carrying matches this change" (first (noticings k))))
    (is (search "no reminder was needed" (first (noticings k))))
    (is (= 1 (obj-get (first (carried-items k)) "times_considered")) "marked considered so jitter cannot spam")
    (is (find-if (lambda (s) (equal "arrival" (getf s :kind))) (now-visible-signals k "operator"))
        "arrival also recorded in now_window")
    ;; Location bounce within 1h cooldown does not re-fire the same standing intention
    (advance 300) (fix k 10.7d0 20.4d0) (advance 200) (fix k 10.7d0 20.4d0)
    (advance 300) (fix k 10.0001d0 21.0d0) (advance 200) (fix k 10.0001d0 21.0d0)
    (is (= 1 (length (noticings k))) "cooldown prevents duplicate fire on jitter")))

(deftest standing-intention-sweep-checks-live-state-and-floor
  ;; Bead v3-km4 asks (2) & (3): fires when already at the place (no transition),
  ;; and enforces the 24-hour floor if no wake ever arrives.
  (with-orienting (k)
    ;; Operator is already at Mom's before the carry is added
    (fix k 10.0001d0 21.0d0)
    (let ((id1 (carry-add k :what "Check in when at Mom's" :why "Test"
                            :condition "when the operator is at Mom's" :by "operator")))
      (is (pai-v3.api::standing-intentions-sweep k) "live-state sweep catches already-met location condition")
      (is (search "matches where the operator is now" (car (last (noticings k)))))
      (is (null (pai-v3.api::standing-intentions-sweep k)) "does not immediately repeat")
      (carry-close k id1 "done" "checked in"))
    ;; Second carry with an unmet condition and no consider_at hits the 24h floor
    (carry-add k :what "Send the tax link once the accountant replies" :why "Test"
                 :condition "when accountant email arrives" :by "operator")
    (is (null (pai-v3.api::standing-intentions-sweep k)) "inside 24h floor, quiet")
    (advance (* 25 3600))
    (is (pai-v3.api::standing-intentions-sweep k) "past 24h floor, one gentle re-evaluation thought fires")
    (is (search "Standing intention floor check" (car (last (noticings k)))))
    (is (null (pai-v3.api::standing-intentions-sweep k)) "once considered, waits another 24h")))

(deftest watch-for-delivers-as-acute-step-note-only-when-agent-opts-in
  ;; Bead v3-j2u.7: watch_for breaks into a running thought only when opted in via
  ;; acute.allowed_sources; otherwise it starts a normal noticing thought as before.
  (with-orienting (k)
    (let ((watch (pai-v3.mind::tool-run (gethash "watch_for" pai-v3.mind::*tools*))))
      (funcall watch k nil (obj "action" "set" "what" "arriving at Mom's" "why" "greet them"))
      (let ((running (request-thought k "work" "busy" :audience "operator")))
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='running' WHERE id=?1" running)
        ;; Default acute.allowed_sources excludes watch_for -> normal noticing thought
        (fix k 10.7d0 20.4d0)
        (advance 700) (fix k 10.0001d0 21.0d0) (advance 200) (fix k 10.0001d0 21.0d0)
        (is (= 1 (length (noticings k))) "refused by acute default, falls back to noticing thought")
        ;; Now opt in to watch_for -> breaks into the running thought via step note
        (change-setting k "acute.allowed_sources" (list "operator_urgent" "carried_due" "watch_for")
                        :origin (obj "principal_type" "self"))
        (advance 700) (fix k 10.7d0 20.4d0) (advance 200) (fix k 10.7d0 20.4d0)
        (advance 700) (fix k 10.0001d0 21.0d0) (advance 200) (fix k 10.0001d0 21.0d0)
        (let ((note (pai-v3.mind::acute-step-note k running "clock" "{}" nil "noon")))
          (is (and note (search "a change you were watching for" note)) "delivered as acute step note")
          (is (and note (search "greet them" note)) "carries the watch reason"))))))

(run-suite "api-orienting")
