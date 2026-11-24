(handler-bind ((warning #'muffle-warning))
  (ql:quickload "pai-v3-maintenance" :silent t))
(in-package #:pai-v3.test)
(use-package '#:pai-v3.maintenance)

;;; The stream measure's analysis (bead v3-j2u.3): what each thought saw is
;;; rebuilt by the slot's own function, its arm recomputed from the secret, the
;;; withheld row classed from what is stored, and the fixed metrics read from
;;; the thought's own steps.

(defmacro with-stream-store ((k) &body body)
  `(let ((secrets (db-open (format nil "/tmp/pai-v3-sm-secrets-~d.db" (random 100000000)) :key *test-key*)))
     (pai-v3.trust:open-secrets secrets)
     (unwind-protect
          (with-clock (at-hour 12)
            (with-temp-kernel (,k)
              (change-setting ,k "time.zone" "UTC" :origin (obj "principal_type" "operator"))
              (change-setting ,k "notifications.policy" (obj "quiet_hours" (obj "enabled" :false "start_minute" 0 "end_minute" 0))
                              :origin (obj "principal_type" "operator"))
              (append! ,k "google.account.connected" (obj "account" "home" "scopes" "" "mail_since_ms" 0))
              ,@body))
       (pai-v3.trust:close-secrets) (db-close secrets))))

(defun %sm-mail (k id from subject &key bulk)
  (append! k "mail.seen" (obj "account" "home" "message_id" id "from" from "subject" subject "snippet" ""
                              "date_ms" 1 "bulk" (if bulk t :false))))

(defun %sm-attend (k)
  (pai-v3.api::attend-external k "home" (third (first (pai-v3.api::google-accounts k)))))

(deftest the-stream-measure-rebuilds-what-each-thought-saw
  (with-stream-store (k)
    (let ((since (iso8601 (now))))
      (let ((before (pai-v3.mind:request-thought k "work" "before any pass" :audience "operator")))
        (declare (ignore before)))
      (advance 60)
      (%sm-mail k "m1" "Shop <deals@shop.example>" "Big sale" :bulk t)
      (%sm-attend k)                                                     ; a pass naming nothing: one routine item
      (advance 60)
      (let* ((ids (loop repeat 40 collect (pai-v3.mind:request-thought k "work" "after the pass" :audience "operator")))
             (crew (pai-v3.mind:request-thought k "work" "a crew thought" :audience "peer:crew"))
             (one (first ids)))
        (declare (ignore crew))
        (append! k "thought.step" (obj "thought_id" one "kind" "tool_call" "part" 0 "text" "" "tool" "calendar"))
        (advance 600)                                                    ; ten minutes later, a thought opens the mail
        (let ((later (pai-v3.mind:request-thought k "work" "later" :audience "operator")))
          (append! k "thought.step" (obj "thought_id" later "kind" "tool_call" "part" 0 "text" "" "tool" "mail"))
          (setf ids (append ids (list later))))
        (let* ((rows (stream-measure-rows k since))
               (after (remove-if-not (lambda (r) (member (getf r :id) ids)) rows))
               (first-row (find one rows :key (lambda (r) (getf r :id)))))
          (is (= 42 (length rows)) "stream-audience thoughts only: the crew thought is left out")
          (is (not (getf (first rows) :eligible)) "a thought before any pass saw nothing it could lose")
          (is (every (lambda (r) (getf r :eligible)) after) "after a pass naming nothing, every thought is eligible")
          (is (every (lambda (r) (eq :set-aside-new-items (getf r :class))) after) "classed from what is stored")
          (is (every (lambda (r) (eq (eq :trial (getf r :arm)) (pai-v3.api::stream-trial-p k (getf r :id)))) after)
              "the arm is the live trial's own choice")
          (is (some (lambda (r) (eq :trial (getf r :arm))) after) "both arms occur")
          (is (some (lambda (r) (eq :control (getf r :arm))) after))
          (is (every (lambda (r) (eq (getf r :treated) (eq :trial (getf r :arm)))) after) "an eligible trial thought was treated")
          (is (getf first-row :tool) "its own calendar call counts for (a)")
          (is (getf (find (second ids) rows :key (lambda (r) (getf r :id))) :later)
              "and for (c), a later thought of the same audience within the hour"))
        (let ((report (stream-measure-report k since)))
          (is (= 41 (getf report :eligible)))
          (is (= 0 (getf report :bugs)))
          (is (search "eligible" (stream-measure-text report))))))))

(run-suite "maintenance-stream-measure")
