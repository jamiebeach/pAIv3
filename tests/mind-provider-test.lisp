(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Provider tests use a fake transport: no network, no spend.

(defvar *behaviour* nil)
(define-handler "test.step" :run (lambda (k w) (funcall *behaviour* k w)))

(defun fake (status body &key headers chunks)
  "A transport returning STATUS and BODY, or streaming CHUNKS (strings)."
  (lambda (url headers-in body-in &key stream-fn timeout)
    (declare (ignore url headers-in body-in timeout))
    (when (and stream-fn chunks) (mapc stream-fn chunks))
    (values status headers (if stream-fn "" body))))

(defun profile (transport)
  (make-provider-profile :name "test" :base-url "http://fake" :model "m1"
                         :transport transport))

(defun user (text) (list (obj "role" "user" "content" text)))

(defun ok-body (text &key (prompt 10) (completion 5) cost)
  (json-encode (obj "choices" (list (obj "message" (obj "content" text) "finish_reason" "stop"))
                    "usage" (obj "prompt_tokens" prompt "completion_tokens" completion "cost" cost))))

(deftest completion-records-usage-and-spend
  (with-temp-kernel (k)
    (let ((r (complete k (profile (fake 200 (ok-body "hello" :cost 0.0123))) (user "hi"))))
      (is (string= "hello" (obj-get r "content")))
      (is (= 12300 (spent-today k "background")) "reported cost becomes spend")
      (is (string= "ready" (projection-status k "provider_calibration"))))))

(defun thinking-only (completion reasoning)
  (json-encode (obj "choices" (list (obj "message" (obj "content" "" "reasoning" "planning the chapter at length") "finish_reason" "length"))
                    "usage" (obj "prompt_tokens" 100 "completion_tokens" completion "cost" 0.002
                                 "completion_tokens_details" (obj "reasoning_tokens" reasoning)))))

(deftest a-model-that-thinks-until-it-runs-out-is-asked-again-with-room
  (with-temp-kernel (k)
    (let* ((asked '())
           (script (list (thinking-only 8192 8191) (ok-body "Chapter one begins." :cost 0.004)))
           (p (make-provider-profile :name "voice" :base-url "http://fake" :model "m1" :max-tokens 8192
                                     :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                  (declare (ignore url headers stream-fn timeout allow-private))
                                                  (push (obj-get (json-parse body) "max_tokens") asked)
                                                  (values 200 nil (pop script)))))
           (r (complete k p (user "write a chapter"))))
      (is (equal "Chapter one begins." (obj-get r "content")) "the second ask answered")
      (is (equal '(8192 32768) (reverse asked)) "with four times the room")
      (is (= 1 (or (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE agent_id=?1 AND event_type=?2 LIMIT 1" "test-agent" "provider.call.failed") 0))
          "the first attempt is still recorded as a failure")
      (is (= 6000 (spent-today k "background")) "and both attempts are billed: 2000 + 4000 microusd"))))

(deftest a-local-server-goes-direct-unless-it-is-reached-through-the-proxy
  ;; the operator, 2026-11-29: Specter has no route out but the egress proxy, so her
  ;; local model server on the tailnet is reached through it (the proxy pins it).
  (with-temp-kernel (k)
    (flet ((private-asked (profile-json)
             (let* ((seen :unset)
                    (p (pai-v3.mind::%profile profile-json)))
               (setf (pai-v3.mind::provider-profile-transport p)
                     (lambda (url headers body &key stream-fn timeout allow-private)
                       (declare (ignore url headers body stream-fn timeout))
                       (setf seen allow-private)
                       (values 200 nil (ok-body "hi" :cost 0))))
               (complete k p (user "hello"))
               seen)))
      (is (eq t (private-asked (obj "name" "l" "base_url" "http://box/v1" "model" "m" "local" t))) "local: called directly")
      (is (null (private-asked (obj "name" "l" "base_url" "https://box/v1" "model" "m" "local" t "via_proxy" t)))
          "local and via_proxy: through the egress proxy")
      (is (null (private-asked (obj "name" "r" "base_url" "https://api/v1" "model" "m" "secret" "x"))) "remote: always the proxy"))))

(deftest a-local-model-gets-one-system-message-first
  ;; Qwen's template in llama.cpp refuses a system message anywhere but first.
  (let ((out (pai-v3.mind::%system-first
              (list (obj "role" "system" "content" "You are Alpha.")
                    (obj "role" "system" "content" "Where you are: the room.")
                    (obj "role" "user" "content" "Hello")
                    (obj "role" "system" "content" "Allowance nearly spent.")
                    (obj "role" "assistant" "content" "Hi.")))))
    (is (= 4 (length out)))
    (is (equal "system" (obj-get (first out) "role")))
    (is (equal (format nil "You are Alpha.~%~%Where you are: the room.") (obj-get (first out) "content")) "the leading ones are one")
    (is (= 1 (count "system" out :key (lambda (m) (obj-get m "role")) :test #'equal)) "and only one")
    (is (equal "(System note) Allowance nearly spent." (obj-get (third out) "content")) "a later one stays in place as a note")
    (is (equal "user" (obj-get (third out) "role")))))

(deftest a-request-with-an-image-carries-the-thinking-budget
  ;; the operator, 2026-12-03: thinking on a look is capped, not turned off.
  (with-temp-kernel (k)
    (let* ((sent '())
           (p (make-provider-profile :name "local" :base-url "http://fake" :model "m1" :local t :secret nil
                                     :image-reasoning-budget 400
                                     :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                  (declare (ignore url headers stream-fn timeout allow-private))
                                                  (push (json-parse body) sent)
                                                  (values 200 nil (ok-body "A cat."))))))
      (complete k p (list (obj "role" "user" "content"
                               (list (obj "type" "text" "text" "what is this?")
                                     (obj "type" "image_url" "image_url" (obj "url" "data:image/png;base64,AAAA"))))))
      (is (eql 400 (obj-get (first sent) "reasoning_budget_tokens")) "a request with an image is capped")
      (is (search "time to answer" (obj-get (first sent) "reasoning_budget_message")) "and told why it stopped")
      (complete k p (user "a thought, no picture"))
      (is (null (obj-get (first sent) "reasoning_budget_tokens")) "a request without one is not")
      (complete k (profile (lambda (url headers body &key stream-fn timeout allow-private)
                             (declare (ignore url headers stream-fn timeout allow-private))
                             (push (json-parse body) sent) (values 200 nil (ok-body "ok"))))
                (list (obj "role" "user" "content" (list (obj "type" "image_url" "image_url" (obj "url" "data:image/png;base64,AAAA"))))))
      (is (null (obj-get (first sent) "reasoning_budget_tokens")) "nor is a profile with no budget set"))))

(deftest asking-again-happens-once-and-only-when-out-of-room
  (with-temp-kernel (k)
    (let* ((calls 0)
           (p (make-provider-profile :name "voice" :base-url "http://fake" :model "m1" :max-tokens 8192
                                     :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                  (declare (ignore url headers body stream-fn timeout allow-private))
                                                  (incf calls)
                                                  (values 200 nil (thinking-only 32768 32767))))))
      (signals provider-failure (complete k p (user "write a chapter")))
      (is (= 2 calls) "one more ask, not a loop"))
    (let* ((calls 0)
           (p (make-provider-profile :name "voice" :base-url "http://fake" :model "m1" :max-tokens 8192
                                     :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                  (declare (ignore url headers body stream-fn timeout allow-private))
                                                  (incf calls)
                                                  (values 200 nil (thinking-only 4096 485))))))
      (signals provider-failure (complete k p (user "hi")))
      (is (= 2 calls) "out of room with nothing to show is asked again, however the tokens went (bead v3-81b)"))
    ;; v3-az3: a model that ends on its own with nothing ("Done. The draft is
    ;; queued", thinking it had acted) is asked once more and told so.
    (let* ((calls 0) (bodies '())
           (p (make-provider-profile :name "voice" :base-url "http://fake" :model "m1" :max-tokens 8192
                                     :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                  (declare (ignore url headers stream-fn timeout allow-private))
                                                  (incf calls)
                                                  (push body bodies)
                                                  (values 200 nil (json-encode (obj "choices" (list (obj "message" (obj "content" "") "finish_reason" "stop"))
                                                                                    "usage" (obj "prompt_tokens" 100 "completion_tokens" 3 "cost" 0.0001))))))))
      (signals provider-failure (complete k p (user "hi")))
      (is (= 2 calls) "an empty answer that ended on its own is asked again once, never in a loop")
      (is (search "without a reply and without a tool call" (first bodies)) "and the second ask says it said nothing")
      (is (not (search "without a reply" (second bodies))) "the first ask is untouched"))
    (flet ((failed () (or (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE agent_id=?1 AND event_type=?2 LIMIT 1" "test-agent" "provider.call.failed") 0)))
      (let* ((calls 0) (before (failed))
             (p (make-provider-profile :name "voice" :base-url "http://fake" :model "m1" :max-tokens 8192
                                       :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                    (declare (ignore url headers body stream-fn timeout allow-private))
                                                    (incf calls)
                                                    (values 200 nil (if (= calls 1)
                                                                        (json-encode (obj "choices" (list (obj "message" (obj "content" "") "finish_reason" "stop"))))
                                                                        (ok-body "Here it is.")))))))
        (is (equal "Here it is." (obj-get (complete k p (user "hi")) "content")) "the second ask's answer is the turn's")
        (is (= (1+ before) (failed)) "and the empty first answer stays on the record")))))

(deftest openrouter-is-told-to-use-only-providers-that-keep-nothing
  ;; operator, 2026-11-22: a provider OpenRouter routed Alpha to was compromised.
  (with-temp-kernel (k)
    (flet ((sent (base-url)
             (let ((body nil))
               (complete k (make-provider-profile :name "t" :base-url base-url :model "m1"
                                                  :transport (lambda (url headers b &key stream-fn timeout)
                                                               (declare (ignore url headers stream-fn timeout))
                                                               (setf body (json-parse b))
                                                               (values 200 nil (ok-body "ok"))))
                         (user "hi"))
               body)))
      (let ((p (obj-get (sent "https://openrouter.ai/api/v1") "provider")))
        (is (eq t (obj-get p "zdr")) "zero data retention required")
        (is (equal "deny" (obj-get p "data_collection")) "and data collection denied"))
      (is (not (nth-value 1 (gethash "provider" (sent "http://host.docker.internal:1234/v1"))))
          "a local server is sent no provider field"))))

(deftest a-profile-can-pin-its-providers
  ;; operator, 2026-11-23: Cohere, Cloudflare, DigitalOcean, in order, and no others.
  (with-temp-kernel (k)
    (let ((body nil))
      (complete k (make-provider-profile :name "t" :base-url "https://openrouter.ai/api/v1" :model "m1"
                                         :providers (list "cohere" "digitalocean")
                                         :transport (lambda (url headers b &key stream-fn timeout)
                                                      (declare (ignore url headers stream-fn timeout))
                                                      (setf body (json-parse b))
                                                      (values 200 nil (ok-body "ok"))))
                (user "hi"))
      (let ((p (obj-get body "provider")))
        (is (equal '("cohere" "digitalocean") (coerce (obj-get p "order") 'list)) "in order")
        (is (member (obj-get p "allow_fallbacks") '(nil :false)) "and no others")
        (is (eq t (obj-get p "zdr")) "zero retention still applies")))
    (is (equal '("cohere") (pai-v3.mind::provider-profile-providers
                            (pai-v3.mind::%profile (obj "name" "x" "base_url" "https://openrouter.ai/api/v1" "model" "m" "providers" (list "cohere")))))
        "read from a settings profile")))

(deftest each-call-records-who-served-it
  ;; Alpha, v3-ko0: "did my calls go through the compromised provider?" must be
  ;; answerable from their own record.
  (with-temp-kernel (k)
    (let ((body (json-encode (obj "id" "gen-123-abc" "provider" "DeepInfra"
                                  "choices" (list (obj "message" (obj "content" "ok") "finish_reason" "stop"))
                                  "usage" (obj "prompt_tokens" 10 "completion_tokens" 2)))))
      (complete k (profile (fake 200 body)) (user "hi"))
      (let ((p (event-payload (event-by-id k (first (latest-event-ids k "provider.call.completed" 1))))))
        (is (equal "DeepInfra" (obj-get p "provider")))
        (is (equal "gen-123-abc" (obj-get p "generation_id")))))
    (complete k (profile (fake 200 (ok-body "plain"))) (user "hi"))
    (let ((p (event-payload (event-by-id k (first (latest-event-ids k "provider.call.completed" 1))))))
      (is (not (nth-value 1 (gethash "provider" p))) "a server that names none leaves it out"))))

(deftest a-local-server-without-a-key-is-sent-none
  (let ((local (pai-v3.mind::%profile (obj "name" "judge" "base_url" "http://127.0.0.1:1234/v1" "model" "q" "local" t)))
        (remote (pai-v3.mind::%profile (obj "name" "main" "base_url" "https://example.com/v1" "model" "m"))))
    (is (null (pai-v3.mind::provider-profile-secret local)))
    (is (equal "provider" (pai-v3.mind::provider-profile-secret remote)) "a remote profile still names its key")
    (with-temp-kernel (k)
      (let ((sent nil))
        (setf (pai-v3.mind::provider-profile-transport local)
              (lambda (url headers body &key stream-fn timeout allow-private)
                (declare (ignore url body stream-fn timeout allow-private))
                (setf sent headers)
                (values 200 nil (ok-body "ok"))))
        (complete k local (user "hi"))
        (is (null (assoc "Authorization" sent :test #'string=)) "no Authorization header")))))

(deftest streaming-delivers-deltas-and-keeps-the-whole
  (with-temp-kernel (k)
    (let* ((seen '())
           (chunks (list (json-encode (obj "choices" (list (obj "delta" (obj "content" "Good ")))))
                         (json-encode (obj "choices" (list (obj "delta" (obj "content" "morning")
                                                                "finish_reason" "stop"))
                                           "usage" (obj "prompt_tokens" 3 "completion_tokens" 2)))))
           (r (complete k (profile (fake 200 nil :chunks chunks)) (user "hi")
                        :on-delta (lambda (d) (push d seen)))))
      (is (equal '("Good " "morning") (reverse seen)))
      (is (string= "Good morning" (obj-get r "content"))))))

(deftest streamed-tool-calls-are-reassembled
  ;; As OpenRouter streams them: the name once, then argument fragments by index.
  (let* ((chunks (list (obj "index" 0 "id" "call_a" "type" "function" "function" (obj "name" "recall" "arguments" ""))
                       (obj "index" 0 "function" (obj "arguments" "{\"about\":"))
                       (obj "index" 1 "id" "call_b" "type" "function" "function" (obj "name" "clock" "arguments" ""))
                       (obj "index" 0 "function" (obj "arguments" "\"tea\"}"))
                       (obj "index" 1 "function" (obj "name" "clock" "arguments" "{}"))))
         (calls (reduce (lambda (acc d) (pai-v3.mind::merge-tool-call-deltas acc (list d))) chunks :initial-value '())))
    (is (= 2 (length calls)))
    (is (equal '("recall" "clock") (mapcar (lambda (c) (obj-get (obj-get c "function") "name")) calls)))
    (is (equal "{\"about\":\"tea\"}" (obj-get (obj-get (first calls) "function") "arguments")))
    (is (equal "{}" (obj-get (obj-get (second calls) "function") "arguments")))
    (is (equal "call_b" (obj-get (second calls) "id")))))

(deftest failures-are-classified
  (with-temp-kernel (k)
    (flet ((class-of-call (transport &optional stream)
             (handler-case
                 (progn (complete k (profile transport) (user "x")
                                  :on-delta (and stream (lambda (d) (declare (ignore d)))))
                        :no-error)
               (provider-failure (f) (failure-class f)))))
      (let ((empty (json-encode (obj "choices" (list (obj "message" (obj "content" ""))))))
            (partial (json-encode (obj "choices" (list (obj "delta" (obj "content" "partial"))))))
            (died (json-encode (obj "error" (obj "message" "upstream died")))))
        (is (eq :transient (class-of-call (fake 429 "slow down"))))
        (is (eq :transient (class-of-call (fake 503 "unavailable"))))
        (is (eq :source (class-of-call (fake 400 "bad request"))))
        (is (eq :source (class-of-call (fake 401 "no key"))))
        (is (eq :model (class-of-call (fake 200 "not json"))))
        (is (eq :model (class-of-call (fake 200 empty))))
        (is (eq :transient (class-of-call (lambda (&rest args)
                                            (declare (ignore args))
                                            (error "connection refused")))))
        (is (eq :transient (class-of-call (fake 200 nil :chunks (list partial died)) t))
            "mid-stream provider error")
        ;; Bead v3-efb: a host not found just now is the network, not configuration.
        (is (eq :transient (class-of-call (lambda (&rest args) (declare (ignore args))
                                            (error 'egress-refused :transient t :reason "openrouter.ai could not be found."))))
            "a failed lookup is retried")
        (is (eq :source (class-of-call (lambda (&rest args) (declare (ignore args))
                                         (error 'egress-refused :reason "no secret named openrouter"))))
            "a refusal by rule is not")))))

(deftest mid-stream-failure-keeps-what-was-received
  (with-temp-kernel (k)
    (let ((partial (json-encode (obj "choices" (list (obj "delta" (obj "content" "I was saying"))))))
          (died (json-encode (obj "error" (obj "message" "upstream died")))))
      (handler-case (complete k (profile (fake 200 nil :chunks (list partial died))) (user "x")
                              :on-delta (lambda (d) (declare (ignore d))))
        (provider-failure (f)
          (is (string= "I was saying" (provider-failure-partial f))))))))

(deftest retry-after-reaches-the-scheduler
  (progn
    (with-clock
      (with-temp-kernel (k)
        (let ((*behaviour* (lambda (k w) (declare (ignore w))
                             (complete k (profile (fake 429 "later" :headers (list (cons "retry-after" "600"))))
                                       (user "x")))))
          (let ((id (request-work k "test.step" "r" nil)))
            (run-scheduler-step k)
            (advance 599)
            (is (eq :idle (run-scheduler-step k)) "waits as long as the provider asked")
            (advance 1)
            (is (eq :ran (first (run-scheduler-step k))))
            (is (= 2 (getf (work-status k id) :attempts)))))))))

(deftest calibration-measures-chars-per-token
  (with-temp-kernel (k)
    (dotimes (i 5)
      (complete k (profile (fake 200 (ok-body "ok" :prompt 10))) (user (make-string 40 :initial-element #\a))))
    (is (= 4.0 (calibrated-chars-per-token k "m1")))))

(deftest an-empty-response-says-why
  (with-temp-kernel (k)
    (let ((profile (make-provider-profile
                    :name "test" :base-url "http://fake" :model "m"
                    :transport (lambda (url headers body &key stream-fn timeout)
                                 (declare (ignore url headers body timeout))
                                 (funcall stream-fn (json-encode (obj "choices" (list (obj "delta" (obj "reasoning" "thinking hard"))))))
                                 (funcall stream-fn (json-encode (obj "choices" (list (obj "delta" (obj) "finish_reason" "length"))
                                                                      "usage" (obj "prompt_tokens" 5 "completion_tokens" 4096
                                                                                   "completion_tokens_details" (obj "reasoning_tokens" 4096)))))
                                 (values 200 nil "")))))
      (let ((reason (handler-case (progn (complete k profile (list (obj "role" "user" "content" "hi"))
                                                   :on-delta (lambda (x) (declare (ignore x))))
                                         nil)
                      (provider-failure (f) (princ-to-string f)))))
        (is (search "empty response (finish: length · 4096 completion tokens, 4096 reasoning" reason) reason)))))

(deftest a-stream-read-as-latin-1-is-decoded-as-utf-8
  (let ((garbled (babel:octets-to-string (babel:string-to-octets "Sam — café ✓" :encoding :utf-8) :encoding :latin-1)))
    (is (equal "Sam — café ✓" (pai-v3.mind::%utf-8-line garbled)) "re-decoded")
    (is (equal "plain ascii" (pai-v3.mind::%utf-8-line "plain ascii")))
    (is (equal "already — right" (pai-v3.mind::%utf-8-line "already — right")) "a correctly read line is left alone")
    (is (equal "café" (pai-v3.mind::%utf-8-line "café")) "Latin-1 text that is not UTF-8 is left alone")))

(deftest streamed-calls-record-ttft-first-content-and-cached-prompt-tokens
  ;; Rev 3 Instrumentation Gate: provider.call.completed captures ttft_ms,
  ;; first_content_ms, and cached_prompt_tokens without breaking old events.
  (with-temp-kernel (k)
    (let* ((chunks (list (json-encode (obj "choices" (list (obj "delta" (obj "reasoning" "hmm")))))
                         (json-encode (obj "choices" (list (obj "delta" (obj "content" "hello")))))
                         (json-encode (obj "choices" (list (obj "delta" (obj) "finish_reason" "stop"))
                                           "usage" (obj "prompt_tokens" 500 "completion_tokens" 20
                                                        "prompt_tokens_details" (obj "cached_tokens" 400)))))))
      (complete k (profile (fake 200 nil :chunks chunks)) (user "hi")
                :on-delta (lambda (d) (declare (ignore d))))
      (let* ((id (first (latest-event-ids k "provider.call.completed" 1)))
             (p (event-payload (event-by-id k id))))
        (is (= 400 (obj-get p "cached_prompt_tokens")) "extracts prompt_tokens_details.cached_tokens")
        (is (and (integerp (obj-get p "ttft_ms")) (>= (obj-get p "ttft_ms") 0)) "records ttft_ms")
        (is (and (integerp (obj-get p "first_content_ms")) (>= (obj-get p "first_content_ms") (obj-get p "ttft_ms")))
            "first_content_ms is >= ttft_ms")))))


(deftest a-profile-reasoning-budget-applies-to-every-request
  ;; the operator, 2026-12-04: a quick route turns thinking off; an image keeps its own cap.
  (with-temp-kernel (k)
    (let* ((sent '())
           (p (make-provider-profile :name "local" :base-url "http://fake" :model "m1" :local t :secret nil
                                     :reasoning-budget 0 :image-reasoning-budget 400
                                     :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                                  (declare (ignore url headers stream-fn timeout allow-private))
                                                  (push (json-parse body) sent)
                                                  (values 200 nil (ok-body "Oh."))))))
      (complete k p (user "a bump"))
      (is (eql 0 (obj-get (first sent) "reasoning_budget_tokens")) "no thinking")
      (is (eq :false (obj-get (obj-get (first sent) "chat_template_kwargs") "enable_thinking")) "and the template is told so")
      (complete k p (list (obj "role" "user" "content" (list (obj "type" "image_url" "image_url" (obj "url" "data:image/png;base64,AAAA"))))))
      (is (eql 400 (obj-get (first sent) "reasoning_budget_tokens")) "an image keeps its own cap"))))


;;; Tool calls written as text (Strata serving Qwen 4, 2026-12-10).
(defun %tt-tools ()
  (list (obj "type" "function" "function" (obj "name" "web_fetch" "parameters" (obj "type" "object" "properties" (obj "url" (obj "type" "string")))))
        (obj "type" "function" "function" (obj "name" "read_forum" "parameters" (obj "type" "object" "properties" (obj "limit" (obj "type" "integer") "thread" (obj "type" "string")))))))

(deftest a-tool-call-written-as-text-is-taken-as-the-call
  (multiple-value-bind (calls rest)
      (pai-v3.mind::salvage-text-tool-calls
       (format nil "Let me read it.~%<tool_call>~%<function=web_fetch>~%<parameter=url>~%https://en.wikipedia.org/wiki/Analytical_engine~%</parameter>~%</function>~%</tool_call>")
       (%tt-tools))
    (is (= 1 (length calls)))
    (is (equal "web_fetch" (obj-get (obj-get (first calls) "function") "name")))
    (is (equal "https://en.wikipedia.org/wiki/Analytical_engine"
               (obj-get (json-parse (obj-get (obj-get (first calls) "function") "arguments")) "url")))
    (is (equal "Let me read it." rest) "the call is taken out of the text")))

(deftest text-tool-calls-take-declared-types-json-bodies-and-an-unclosed-last-block
  (let ((calls (pai-v3.mind::salvage-text-tool-calls
                (format nil "<tool_call>{\"name\": \"read_forum\", \"arguments\": {\"limit\": 5}}</tool_call>~%<tool_call><function=read_forum><parameter=limit>3</parameter><parameter=thread>abc</parameter></function>")
                (%tt-tools))))
    (is (= 2 (length calls)))
    (is (eql 5 (obj-get (json-parse (obj-get (obj-get (first calls) "function") "arguments")) "limit")))
    (let ((a (json-parse (obj-get (obj-get (second calls) "function") "arguments"))))
      (is (eql 3 (obj-get a "limit")) "an integer parameter is a number")
      (is (equal "abc" (obj-get a "thread"))))))

(deftest a-text-tool-call-for-a-tool-not-offered-stays-text
  (is (null (pai-v3.mind::salvage-text-tool-calls "<tool_call><function=delete_everything></function></tool_call>" (%tt-tools))))
  (is (null (pai-v3.mind::salvage-text-tool-calls "<tool_call><function=web_fetch></function></tool_call>" nil)) "no tools offered, nothing taken")
  (is (null (pai-v3.mind::salvage-text-tool-calls "I would use web_fetch here." (%tt-tools)))))


(deftest a-completed-call-with-a-text-tool-call-returns-the-call
  (with-temp-kernel (k)
    (let ((r (complete k (profile (fake 200 (ok-body (format nil "<tool_call>~%<function=web_fetch>~%<parameter=url>https://example.org</parameter>~%</function>~%</tool_call>"))))
                       (user "fetch it") :tools (%tt-tools))))
      (is (equal "tool_calls" (obj-get r "finish_reason")))
      (is (equal "web_fetch" (obj-get (obj-get (first (obj-get r "tool_calls")) "function") "name")))
      (is (equal "" (obj-get r "content"))))))


(deftest a-text-call-to-a-usable-tool-not-in-hand-is-taken
  ;; Aria, 12-11: chess was usable in her thought but not in hand (only the
  ;; index line), so her written call was dropped. The runner runs a
  ;; structured call to such a tool; a written one is taken the same way.
  (with-temp-kernel (k)
    (let* ((chess (obj "type" "function" "function" (obj "name" "chess" "parameters" (obj "type" "object" "properties" (obj "action" (obj "type" "string"))))))
           (r (let ((pai-v3.mind::*callable-tool-specs* (list chess)))
                (complete k (profile (fake 200 (ok-body (format nil "<tool_call>~%<function=chess>~%<parameter=action>~%look~%</parameter>~%</function>~%</tool_call>"))))
                          (user "look at the board") :tools (%tt-tools)))))
      (is (equal "tool_calls" (obj-get r "finish_reason")))
      (is (equal "chess" (obj-get (obj-get (first (obj-get r "tool_calls")) "function") "name")))
      (is (equal "look" (obj-get (json-parse (obj-get (obj-get (first (obj-get r "tool_calls")) "function") "arguments")) "action"))))
    (let ((r (complete k (profile (fake 200 (ok-body "<tool_call><function=chess><parameter=action>look</parameter></function></tool_call>")))
                       (user "look") :tools (%tt-tools))))
      (is (null (obj-get r "tool_calls")) "a tool this thought may not use stays text"))))

(deftest a-streamed-text-tool-call-is-not-shown
  (let ((shown '()))
    (with-temp-kernel (k)
      (complete k (profile (fake 200 "" :chunks (mapcar (lambda (c) (json-encode (obj "choices" (list (obj "delta" (obj "content" c))))))
                                                        (list "Checking. <tool" "_call>" "<function=web_fetch><parameter=url>u</parameter></function></tool_call>"))))
                (user "go") :tools (%tt-tools) :on-delta (lambda (s) (push s shown))))
    (is (equal "Checking. " (apply #'concatenate 'string (reverse shown))) "only the text before the call was shown, even with the tag split across pieces")))

(run-suite "mind-provider")
