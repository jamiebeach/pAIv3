(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Personal and payment data never reach a remote model (operator, 2026-11-23).

(defun pii-round (text)
  (let ((map (make-hash-table :test 'equal)))
    (values (pai-v3.mind::tokenize-pii text map) map)))

(deftest each-kind-is-tokenized
  (dolist (case (list '("Write to sam.example@example.test today" "sam.example" "@example.test")
                      '("Call me at (416) 555-0199 after six" "555-0199" "PHONE_")
                      '("Call +1 416 555 0199" "555 0199" "PHONE_")
                      '("Card 4111 1111 1111 1111 exp 12/28" "4111" "CARD_")
                      '("SIN 046 454 286 on file" "046 454 286" "ID_")
                      '("SSN 123-45-6789" "123-45-6789" "ID_")
                      '("IBAN GB82 WEST 1234 5698 7654 32" "WEST 1234" "IBAN_")
                      '("Your account number: 00123456789 is active" "00123456789" "ACCT_")
                      '("Your verification code is 482913. Do not share it." "482913" "CODE_")
                      '("Do not share: 3006 is your one-time code" "3006" "CODE_")
                      (list (concatenate 'string "key sk_" "live_51HxAbCdEfGhIjKlMnOpQrStUv here")
                            (concatenate 'string "sk_" "live_51") "KEY_")))
    (destructuring-bind (text gone present) case
      (let ((out (pii-round text)))
        (is (not (search gone out)) (format nil "~a: the value is gone" text))
        (is (search present out) (format nil "~a: ~a" text out))))))

(deftest ordinary-identifiers-are-left-alone
  ;; The crew's work is identifier-heavy; none of this is personal.
  (dolist (text '("bead v3-km3, commit d5cf151a122, event 609194, thought 598618"
                  "2026-11-23T16:22:34Z, 16:22, version 1.2.3, port 8092"
                  "forum last_at 1795441915 and 4 checks, 52 failures"
                  "a9e6edf83ee act-1f3ldjka8 lane-1f3ks56tu"))
    (is (equal text (pii-round text)) text)))

(deftest a-token-is-stable-and-restores
  (multiple-value-bind (a map) (pii-round "sam.example@example.test and 416-555-0199")
    (is (equal a (pii-round "sam.example@example.test and 416-555-0199")) "the same value reads the same")
    (is (equal "sam.example@example.test and 416-555-0199" (pai-v3.mind::restore-pii a map)))))

(deftest a-remote-call-sees-tokens-and-the-caller-sees-values
  (with-temp-kernel (k)
    (let* ((sent nil)
           (profile (make-provider-profile
                     :name "t" :base-url "https://openrouter.ai/api/v1" :model "m1"
                     :transport (lambda (url headers b &key stream-fn timeout)
                                  (declare (ignore url headers stream-fn timeout))
                                  (setf sent b)
                                  (let* ((body (json-parse b))
                                         (user (obj-get (second (coerce (obj-get body "messages") 'list)) "content"))
                                         (tok (subseq user (search "user_" user) (+ (search "@example.test" user) 13))))
                                    (values 200 nil
                                            (json-encode (obj "choices" (list (obj "finish_reason" "tool_calls"
                                                                                   "message" (obj "content" (format nil "Sending to ~a now." tok)
                                                                                                  "tool_calls" (list (obj "id" "c1" "type" "function"
                                                                                                                          "function" (obj "name" "mail" "arguments" (format nil "{\"to\":\"~a\"}" tok)))))))
                                                              "usage" (obj "prompt_tokens" 10 "completion_tokens" 3 "cost" 0.0001))))))))
           (reply (complete k profile (list (obj "role" "system" "content" "You help.")
                                            (obj "role" "user" "content" "Mail sam.example@example.test, card 4111 1111 1111 1111")))))
      (is (not (search "sam.example" sent)) "the address never left")
      (is (not (search "4111 1111" sent)) "nor the card")
      (is (search "@example.test" sent) "the domain did")
      (is (search "sam.example@example.test" (obj-get reply "content")) "the reply is restored")
      (is (search "sam.example@example.test" (obj-get (obj-get (first (obj-get reply "tool_calls")) "function") "arguments"))
          "and the tool receives the real address"))))

(deftest a-token-split-across-streamed-pieces-is-restored
  (let ((map (make-hash-table :test 'equal)) (heard '()))
    (let ((tok (pai-v3.mind::tokenize-pii "416-555-0199" map)))
      (multiple-value-bind (delta flush) (pai-v3.mind::restoring-delta (lambda (s) (push s heard)) map)
        (funcall delta "Call ")
        (funcall delta (subseq tok 0 4))
        (funcall delta (subseq tok 4))
        (funcall delta " tonight.")
        (funcall flush)
        (let ((all (apply #'concatenate 'string (reverse heard))))
          (is (equal "Call 416-555-0199 tonight." all) all))))))

(deftest a-local-model-is-sent-values-as-they-are
  (with-temp-kernel (k)
    (let ((sent nil))
      (flet ((transport (&rest args)
               (setf sent (third args))
               (values 200 nil (json-encode (obj "choices" (list (obj "finish_reason" "stop" "message" (obj "content" "ok")))
                                                 "usage" (obj "prompt_tokens" 1 "completion_tokens" 1))))))
        (complete k (make-provider-profile :name "l" :base-url "http://host.docker.internal:1234/v1" :model "q"
                                           :local t :secret nil :transport #'transport)
                  (list (obj "role" "user" "content" "sam.example@example.test")))
        (is (search "sam.example@example.test" sent))))))

(run-suite "mind-pii")
