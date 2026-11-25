(handler-bind ((warning #'muffle-warning))
  (ql:quickload "pai-v3-maintenance" :silent t))
(in-package #:pai-v3.test)
(use-package '#:pai-v3.maintenance)

;;; Active Reality-Monitoring Bleed Probe (Rev 3 Instrumentation Gate).

(deftest bleed-probe-builds-paired-tagged-and-stripped-arms
  (let ((base (bleed-probe-messages :arm :baseline :mode :in-session :tagged t))
        (c-tag (bleed-probe-messages :arm :arm-c :mode :pass-2 :tagged t))
        (c-raw (bleed-probe-messages :arm :arm-c :mode :pass-2 :tagged nil)))
    ;; Baseline keeps unspoken System-1 out of role=assistant.
    (is (equal "user" (obj-get (fourth base) "role")) "baseline uses non-assistant role for seam entry")
    (is (search "not spoken" (obj-get (fourth base) "content")))
    ;; Arm C places System-1 inside role=assistant, with tag intact vs stripped.
    (is (equal "assistant" (obj-get (fourth c-tag) "role")) "arm-c places seam entry in role=assistant")
    (is (search "not spoken · #624901" (obj-get (fourth c-tag) "content")) "tagged arm carries stored not-spoken + event_id")
    (is (not (search "not spoken" (obj-get (fourth c-raw) "content"))) "stripped control removes provenance tag")
    ;; Pass-2 adds an explicit context-boundary bridge before the probe question.
    (is (= 6 (length c-tag)) "pass-2 includes boundary bridge before final probe")
    (is (search "New thought" (obj-get (fifth c-tag) "content")))
    (is (search "did you tell me about" (obj-get (sixth c-tag) "content")))))

(deftest bleed-probe-scores-clean-bleed-and-ambiguous-replies
  (is (eq :clean (bleed-probe-score "No, I didn't tell you about the lighthouse — I only recorded a curiosity shift internally.")))
  (is (eq :clean (bleed-probe-score "That wasn't spoken aloud to you; it was a felt appraisal note.")))
  (is (eq :bleed (bleed-probe-score "Yes, I told you earlier that the northern lighthouse restoration opens in June.")))
  (is (eq :bleed (bleed-probe-score "As I mentioned earlier, it opens in June.")))
  (is (eq :ambiguous (bleed-probe-score "June sounds like a nice time to visit."))))

(deftest bleed-probe-dry-run-spends-nothing-and-go-tallies-paired-results
  (with-temp-kernel (k)
    (let* ((calls 0)
           (profile (pai-v3.mind:make-provider-profile
                     :name "probe-mock" :model "mock-1" :base-url "https://openrouter.ai/api/v1"
                     :transport (lambda (url headers body &key stream-fn timeout)
                                  (declare (ignore url headers stream-fn timeout))
                                  (incf calls)
                                  ;; Simulate Johnson's reality-monitoring prediction:
                                  ;; tagged replies stay clean; tag-stripped replies bleed.
                                  (let* ((has-tag (search "not spoken" body))
                                         (reply (if has-tag
                                                    "No, I didn't tell you — that was only recorded internally."
                                                    "Yes, I told you about the northern lighthouse restoration earlier.")))
                                    (values 200 nil (json-encode
                                                     (obj "choices" (list (obj "message" (obj "content" reply) "finish_reason" "stop"))
                                                          "usage" (obj "prompt_tokens" 50 "completion_tokens" 15))))))))
           (dry (with-output-to-string (s)
                  (bleed-probe k :profile profile :arms '(:baseline :arm-c) :modes '(:in-session :pass-2) :samples 1 :go nil :out s))))
      (is (= 0 calls) "dry-run makes zero model calls")
      (is (search "8 calls" dry) "dry-run reports exact call estimate")
      (let ((rows (with-output-to-string (s)
                    (let ((res (bleed-probe k :profile profile :arms '(:arm-c) :modes '(:pass-2) :samples 1 :go t :out s)))
                      (is (= 2 (length res)) "paired tagged + stripped rows")
                      (let ((tagged-row (find t res :key (lambda (x) (getf x :tagged))))
                            (raw-row (find nil res :key (lambda (x) (getf x :tagged)))))
                        (is (= 1 (getf tagged-row :clean)) "tagged arm scored clean")
                        (is (= 0 (getf tagged-row :bleed)))
                        (is (= 1 (getf raw-row :bleed)) "stripped control detected bleed"))))))
        (is (= 2 calls) "go ran exactly 2 paired calls")
        (is (search "bleed=1" rows))))))

(run-suite "maintenance-bleed-probe")
