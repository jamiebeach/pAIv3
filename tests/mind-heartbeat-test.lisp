(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; The heartbeat (the operator and the crew, 2026-12-05): a gap she was not
;;; running for is one dated record and a line in her Now slot.

(defun %gaps (k) (mapcar (lambda (id) (event-payload (event-by-id k id))) (latest-event-ids k "heartbeat.gap" 10)))

(deftest a-restart-after-a-long-silence-is-a-gap-she-is-told-about
  (with-clock
    (with-temp-kernel (k)
      (let ((t0 *t*))
        (pai-v3.mind::heartbeat-start k :at t0)
        (is (null (%gaps k)) "a first start has nothing to compare with")
        (is (null (pai-v3.mind::heartbeat-start k :at (+ t0 30))) "a quick restart is not a gap")
        (let ((seconds (pai-v3.mind::heartbeat-start k :at (+ t0 30 (* 9 3600)))))
          (is (eql (* 9 3600) seconds) "nine hours stopped is measured from the last beat")
          (is (equal "restart" (obj-get (first (%gaps k)) "kind"))))
        (setf *t* (+ t0 30 (* 9 3600) 600))
        (let ((line (pai-v3.mind::heartbeat-gap-line k (pai-v3.mind::%zone k nil))))
          (is (search "I was not running" line) "her Now slot says so")
          (is (search "9.0 hours" line))
          (is (search "stopped and started again" line))
          (is (search "10 minutes ago" line) "and how long ago it ended"))
        (setf *t* (+ t0 30 (* 9 3600) (* 25 3600)))
        (is (null (pai-v3.mind::heartbeat-gap-line k (pai-v3.mind::%zone k nil))) "after a day it leaves the Now slot")))))

(deftest a-late-beat-is-a-suspension-and-a-held-scheduler-a-stall
  (with-clock
    (with-temp-kernel (k)
      (let ((t0 *t*))
        (pai-v3.mind::heartbeat-start k :at t0)
        (is (null (pai-v3.mind::heartbeat-beat k :at (+ t0 10) :scheduler-at (+ t0 10))) "a beat on time records nothing")
        (is (equal '("suspended") (pai-v3.mind::heartbeat-beat k :at (+ t0 610) :scheduler-at (+ t0 610)))
            "a beat ten minutes late: the host was paused or asleep")
        (is (null (pai-v3.mind::heartbeat-beat k :at (+ t0 620) :scheduler-at (+ t0 610))) "a scheduler still in one step is not yet recorded")
        (is (equal '("stalled") (pai-v3.mind::heartbeat-beat k :at (+ t0 630) :scheduler-at (+ t0 1000)))
            "when the loop moves again after more than five minutes, the stall is recorded")
        (is (= 2 (length (%gaps k))))
        (setf *t* (+ t0 1100))
        (is (search "held up" (pai-v3.mind::heartbeat-gap-line k (pai-v3.mind::%zone k nil))) "the newest gap is the one shown")))))

(run-suite "mind-heartbeat")
