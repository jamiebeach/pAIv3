(in-package #:pai-v3.mind)

;;; Provider module (NFR BUD-9, EXT-2; spec §14). One client for
;;; OpenAI-compatible chat completion APIs (OpenRouter, Nous Portal, local
;;; servers). Every call is bounded in time, classified on failure, recorded
;;; with its spend and reported token usage, and can stream.
;;;
;;; The HTTP transport is a function so tests run without a network:
;;;   (funcall transport url headers body-string &key stream-fn timeout)
;;;     -> (values status response-headers body-string)
;;; With STREAM-FN the transport calls it once per SSE data payload string.

(defstruct provider-profile
  name base-url model
  (secret "provider")                     ; name in the secret store (ENC-4)
  (local nil)                             ; base-url is a configured local server
  (via-proxy nil)                         ; a local server reached through the egress proxy (an agent with no other route out)
  (connect-timeout 10) (read-timeout 120)
  (max-tokens 4096) (temperature nil)
  (vision nil)                            ; the model can see images
  (all-tools nil)                         ; give every tool, not the core set and describe_tool
  (reasoning nil)                         ; passed through, e.g. {"max_tokens": 4000}: bounds thinking so a reply has room
  (image-reasoning-budget nil)            ; a local llama.cpp server: thinking tokens allowed on a request that carries an image
  (reasoning-budget nil)                  ; a local llama.cpp server: thinking tokens allowed on every request; 0 = no thinking
  (providers nil)                         ; OpenRouter provider slugs to use, in order, and no others (operator, 2026-11-23)
  (microusd-per-1k-prompt 0) (microusd-per-1k-completion 0)  ; when no reported cost
  (transport #'http-transport))

(define-event-type "provider.call.completed"
  :schema (("profile" :string) ("model" :string)
           ("estimated_prompt_tokens" :integer)
           ("prompt_tokens" :integer) ("completion_tokens" :integer)
           ("cached_prompt_tokens" :integer :optional)
           ("prompt_chars" :integer)
           ("microusd" :integer) ("milliseconds" :integer)
           ("ttft_ms" :integer :optional) ("first_content_ms" :integer :optional)
           ("work_id" :integer :optional)
           ;; Who served it, as the gateway says (Alpha, v3-ko0: after a compromised
           ;; provider, "did my calls go through it?" could not be answered from them
           ;; own record), and the gateway's id for the generation.
           ("provider" :string :optional) ("generation_id" :string :optional)))

(define-event-type "provider.call.failed"
  :schema (("profile" :string) ("model" :string) ("class" :string)
           ("status" :integer) ("reason" :string) ("milliseconds" :integer)
           ("work_id" :integer :optional)))

;;; Calibration (spec §14): rolling totals of characters sent and tokens the
;;; provider reported, from which the chars-per-token estimate is derived.

(define-projection "provider_calibration"
  :kind :inline :consumes ("provider.call.completed")
  :tables ("CREATE TABLE IF NOT EXISTS provider_calibration (model TEXT PRIMARY KEY, chars INTEGER NOT NULL, tokens INTEGER NOT NULL, calls INTEGER NOT NULL)")
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (sql-exec db "INSERT INTO provider_calibration(model,chars,tokens,calls) VALUES(?1,?2,?3,1) ON CONFLICT(model) DO UPDATE SET chars=chars+excluded.chars,tokens=tokens+excluded.tokens,calls=calls+1"
                        (obj-get p "model") (obj-get p "prompt_chars") (obj-get p "prompt_tokens")))))

(defun calibrated-chars-per-token (kernel model)
  "Measured characters per token for MODEL, or NIL before enough calls."
  (let ((row (sql-row (kernel-db kernel)
                      "SELECT chars,tokens,calls FROM provider_calibration WHERE model=?1 LIMIT 1" model)))
    (and row (>= (third row) 5) (plusp (second row))
         (/ (first row) (second row) 1.0))))

;;; Transport

(defun %utf-8-line (line)
  "LINE as UTF-8. An event stream with no charset is read as Latin-1, which
turns every multi-byte character into two or three wrong ones; re-decode
such a line, and leave one that was read correctly alone."
  (if (every (lambda (c) (< (char-code c) 256)) line)
      (handler-case (babel:octets-to-string (babel:string-to-octets line :encoding :latin-1) :encoding :utf-8)
        (error () line))
      line))

(defparameter *call-most-seconds* 300
  "The longest a call may go without content, though the connection stays alive.
A provider that stalls behind OpenRouter's keep-alive bytes never trips a read
timeout, and Alpha's thoughts sat on such calls for five and ten minutes
(2026-11-22); past this it fails as transient and is retried or failed over.")

(define-condition call-stalled (error) ()
  (:report (lambda (c s) (declare (ignore c)) (format s "no content for ~d s, though the connection stayed alive" *call-most-seconds*))))

(defun http-transport (url headers body &key stream-fn (timeout 120) allow-private)
  "Post through the kernel's one outbound transport (spec §17)."
  (if (null stream-fn)
      (handler-case
          (sb-ext:with-timeout *call-most-seconds*
            (%http-transport url headers body nil timeout allow-private))
        (sb-ext:timeout () (error 'call-stalled)))
      (%http-transport url headers body stream-fn timeout allow-private)))

(defun %http-transport (url headers body stream-fn timeout allow-private)
  (if stream-fn
      (multiple-value-bind (stream status response-headers)
          (http-request :post url :headers headers :body body :stream t
                                  :read-timeout timeout :allow-private allow-private)
        (unwind-protect
             (if (eql status 200)
                 (let ((content-at (get-universal-time)))
                   (loop for raw = (read-line stream nil)
                         while raw
                         for line = (%utf-8-line raw)
                         when (and (> (length line) 6) (string= "data: " line :end2 6))
                           do (let ((data (string-trim '(#\Return) (subseq line 6))))
                                (setf content-at (get-universal-time))
                                (unless (string= data "[DONE]")
                                  (funcall stream-fn data)))
                         ;; Heartbeats alone keep a stalled call open for ever.
                         when (> (- (get-universal-time) content-at) *call-most-seconds*)
                           do (error 'call-stalled)
                         ;; ": OPENROUTER PROCESSING" and the like: the call is alive.
                         when (and (plusp (length line)) (char= #\: (char line 0)))
                           do (funcall stream-fn :heartbeat))
                   (values status response-headers ""))
                 (values status response-headers
                         (if (streamp stream)
                             (with-output-to-string (s)
                               (loop for line = (read-line stream nil) while line
                                     do (write-line line s)))
                             (or stream ""))))
          (when (streamp stream) (close stream))))
      (multiple-value-bind (body-out status response-headers)
          (http-request :post url :headers headers :body body
                                  :read-timeout timeout :allow-private allow-private)
        (values status response-headers body-out))))

;;; Classification

(defun %header (headers name)
  (cond ((hash-table-p headers) (gethash name headers))
        ((listp headers) (cdr (assoc name headers :test #'string-equal)))))

(defun classify-status (status)
  "Failure class for an HTTP STATUS (spec §14)."
  (cond ((member status '(408 409 425 429)) :transient)
        ((and (integerp status) (>= status 500)) :transient)
        ((eql status 0) :transient)          ; no response: network
        (t :source)))                         ; 400, 401, 403, 404: request or config

(define-condition provider-failure (handler-failure)
  ((status :initarg :status :initform 0 :reader provider-failure-status)
   ;; Text already received before the failure. Never discarded (§13.3):
   ;; the caller keeps it as part of the thought.
   (partial :initarg :partial :initform "" :reader provider-failure-partial)))

;;; Calls

(defun %messages-chars (messages)
  (loop for m in messages
        for c = (obj-get m "content")
        sum (cond ((stringp c) (length c))
                  ;; Parts: count the text, not an image's encoding.
                  ((listp c) (loop for part in c sum (length (obj-get part "text" ""))))
                  (t 0))))

(defun %microusd (profile usage prompt completion)
  (let ((cost (obj-get usage "cost")))
    (if (realp cost)
        (round (* cost 1000000))
        (round (+ (* prompt (provider-profile-microusd-per-1k-prompt profile))
                  (* completion (provider-profile-microusd-per-1k-completion profile)))
               1000))))

(defun merge-tool-call-deltas (calls deltas)
  "Fold streamed tool-call DELTAS into CALLS. A streamed call arrives in
pieces sharing an index: the first names the function, the rest add to its
arguments. A whole call (no index, as in a non-streamed reply) is kept as is."
  (dolist (d deltas calls)
    (let* ((index (obj-get d "index"))
           (call (and index (find index calls :key (lambda (c) (obj-get c "index")) :test #'eql))))
      (if (null call)
          (let ((fn (obj-get d "function")))
            (setf calls (append calls
                                (list (obj "index" index "id" (obj-get d "id") "type" (or (obj-get d "type") "function")
                                           "function" (obj "name" (obj-get fn "name")
                                                           "arguments" (or (obj-get fn "arguments") "")))))))
          (let ((fn (obj-get d "function")) (have (obj-get call "function")))
            (when (obj-get d "id") (setf (gethash "id" call) (obj-get d "id")))
            (when (and (obj-get fn "name") (zerop (length (or (obj-get have "name") ""))))
              (setf (gethash "name" have) (obj-get fn "name")))
            (when (obj-get fn "arguments")
              (setf (gethash "arguments" have)
                    (concatenate 'string (or (obj-get have "arguments") "") (obj-get fn "arguments")))))))))

;;; A tool call written as text. Some local servers (Strata serving Qwen 4,
;;; 2026-12-10) sometimes leave the model's call unparsed in the content and
;;; end the turn with "stop": the model chose the tool, nothing ran, and the
;;; next turn could say it was done. A well-formed block naming a tool that
;;; was offered is taken as the call it is. Two shapes, both Qwen's:
;;;   <tool_call><function=NAME><parameter=K>V</parameter>...</function></tool_call>
;;;   <tool_call>{"name": NAME, "arguments": {...}}</tool_call>

(defun %offered-tool (tools name)
  (find-if (lambda (tl) (equal name (obj-get (obj-get tl "function") "name"))) tools))

(defun %param-value (tool key raw)
  "RAW (a string) as the type TOOL declares for parameter KEY."
  (let* ((props (obj-get (obj-get (obj-get tool "function") "parameters") "properties"))
         (type (and (hash-table-p props) (obj-get (obj-get props key) "type")))
         (v (string-trim '(#\Space #\Tab #\Newline #\Return) raw)))
    (if (member type '("integer" "number" "boolean" "array" "object") :test #'equal)
        (handler-case (json-parse v) (error () v))
        v)))

(defun %between (text start-tag end-tag from)
  "The text between START-TAG and END-TAG at or after FROM, and the index after END-TAG."
  (let ((s (search start-tag text :start2 from)))
    (when s
      (let* ((b (+ s (length start-tag))) (e (search end-tag text :start2 b)))
        (when e (values (subseq text b e) (+ e (length end-tag)) s))))))

(defun %parse-text-tool-call (body tools)
  "One <tool_call> BODY as a tool call object, or NIL."
  (let ((trimmed (string-trim '(#\Space #\Tab #\Newline #\Return) body)))
    (if (and (plusp (length trimmed)) (char= #\{ (char trimmed 0)))
        (let* ((j (ignore-errors (json-parse trimmed)))
               (name (and (hash-table-p j) (obj-get j "name")))
               (args (and name (obj-get j "arguments"))))
          (when (and (stringp name) (%offered-tool tools name))
            (obj "name" name "arguments" (if (stringp args) args (json-encode (or args (obj)))))))
        (let* ((fs (search "<function=" trimmed))
               (fe (and fs (position #\> trimmed :start fs)))
               (name (and fe (string-trim " " (subseq trimmed (+ fs 10) fe))))
               (tool (and name (%offered-tool tools name))))
          (when tool
            (let ((args (obj)) (at fe))
              (loop
                (let* ((ps (search "<parameter=" trimmed :start2 at))
                       (pe (and ps (position #\> trimmed :start ps)))
                       (close (and pe (search "</parameter>" trimmed :start2 pe))))
                  (unless close (return))
                  (let ((key (string-trim " " (subseq trimmed (+ ps 11) pe))))
                    (setf (gethash key args) (%param-value tool key (subseq trimmed (1+ pe) close))))
                  (setf at (+ close 12))))
              (obj "name" name "arguments" (json-encode args))))))))

(defun %stream-before-tool-call (hold text)
  "What of streamed TEXT may be shown, given HOLD (text kept back so far, or
:stop once a tool call has begun). Returns (shown . new-hold): text up to a
<tool_call> is shown, nothing after it, and a tail that could be the start
of the tag waits for the next piece."
  (if (eq hold :stop)
      (cons "" :stop)
      (let* ((all (concatenate 'string hold text))
             (at (search "<tool_call>" all)))
        (if at
            (cons (subseq all 0 at) :stop)
            (let ((keep (loop for n from (min (length all) 10) downto 1
                              when (string= (subseq all (- (length all) n)) "<tool_call>" :end2 n)
                                return n
                              finally (return 0))))
              (cons (subseq all 0 (- (length all) keep)) (subseq all (- (length all) keep))))))))

(defvar *callable-tool-specs* nil
  "Specs of every tool the current thought may use, in hand or not (bound by
thought.lisp). The runner already runs a structured call to any of them; a
call written as text to one is taken the same way, and checked the same way.
Aria, 2026-12-11: chess was usable but not in hand, so her written call was
dropped and the thought ended with nothing done.")

(defun salvage-text-tool-calls (text tools)
  "Tool calls written as text in TEXT, for tools that were offered.
Returns (values calls remaining-text); CALLS is NIL when there are none."
  (when (and tools (search "<tool_call>" text))
    (let ((calls '()) (kept (make-string-output-stream)) (at 0))
      (loop
        (multiple-value-bind (body after start) (%between text "<tool_call>" "</tool_call>" at)
          ;; An unclosed last block (the turn ended mid-close) still counts.
          (unless body
            (let ((s (search "<tool_call>" text :start2 at)))
              (when s (setf body (subseq text (+ s 11)) after (length text) start s))))
          (unless body (write-string text kept :start at) (return))
          (let ((fn (%parse-text-tool-call body tools)))
            (if fn
                (progn (write-string text kept :start at :end start)
                       (push (obj "id" (format nil "text-call-~d" (length calls)) "type" "function" "function" fn) calls))
                (write-string text kept :start at :end after)))
          (setf at after)))
      (when calls
        (values (nreverse calls) (string-trim '(#\Space #\Tab #\Newline #\Return) (get-output-stream-string kept)))))))

(defvar *progress-hook* nil
  "(lambda (detail)) or NIL: called as a streamed call progresses, with an
object of generation_id, output_characters, reasoning_characters,
tool_argument_characters, estimated_output_tokens, heartbeat, and usage
once the call completes. Content-free: counts only.")

(defvar *progress-generation* 0)

(defvar *capture-hook* nil
  "(lambda (kernel call-event request-json response-json)) or NIL: keeps the
exact exchange of a completed call for the observability page.")

(defparameter *room-to-answer-factor* 4
  "When a model spends its whole output allowance thinking, ask again once with this many times the allowance.")
(defparameter *room-to-answer-ceiling* 65536 "...but never more than this many output tokens.")
(defparameter +nothing-said-note+
  "(System note) Your last turn ended without a reply and without a tool call, so nothing you meant to do has happened yet. Do it now: make the call, or write the reply.")

(defun %openrouter-p (profile)
  (let ((url (or (provider-profile-base-url profile) "")))
    (and (search "openrouter.ai" url) t)))

(defun %with-served-by (provider generation payload)
  "PAYLOAD with who served the call and the gateway's generation id, when known."
  (when provider (setf (gethash "provider" payload) provider))
  (when generation (setf (gethash "generation_id" payload) generation))
  payload)

(defun %with-data-policy (profile body)
  "BODY, with OpenRouter told to route only to providers that keep nothing.
Other servers (a local model) are sent no provider field at all."
  (when (%openrouter-p profile)
    (let ((policy (obj "zdr" t "data_collection" "deny")))
      ;; Pinned: these providers, in this order, and no others. Zero retention
      ;; still applies on top, so a pinned provider that keeps data is never used.
      (when (provider-profile-providers profile)
        (setf (gethash "order" policy) (provider-profile-providers profile)
              (gethash "allow_fallbacks" policy) :false))
      (setf (gethash "provider" body) policy)))
  body)

(defun %messages-with-image-p (messages)
  "Whether any of MESSAGES carries an image part."
  (some (lambda (m)
          (let ((c (obj-get m "content")))
            (and (listp c)
                 (some (lambda (part) (and (hash-table-p part) (equal (obj-get part "type") "image_url"))) c))))
        messages))

(defun %with-image-budget (profile messages body)
  "BODY, with the profile's thinking budget when MESSAGES carry an image (the
operator, 2026-12-03: a look at a camera frame thought for 10-30 s on the
local model; capped, not turned off). llama.cpp ends the thinking at the
budget with the note, so the answer still comes."
  (let ((budget (provider-profile-image-reasoning-budget profile))
        (always (provider-profile-reasoning-budget profile)))
    (cond ((and (integerp budget) (>= budget 0) (%messages-with-image-p messages))
           (setf (gethash "reasoning_budget_tokens" body) budget
                 (gethash "reasoning_budget_message" body) (format nil "~%Enough looking; time to answer.~%")))
          ;; A route that answers quickly (room noticing, the operator 2026-12-04)
          ;; caps or turns off thinking on every request.
          ((and (integerp always) (>= always 0))
           (setf (gethash "reasoning_budget_tokens" body) always)
           (when (zerop always)
             (setf (gethash "chat_template_kwargs" body) (obj "enable_thinking" :false))))))
  body)

(defun %system-first (messages)
  "MESSAGES with every system message's content gathered into one leading
system message, and any system message after the conversation began turned
into a user message marked as a note, in place. Local chat templates (Qwen's
in llama.cpp, LM Studio) refuse a system message anywhere but first
(Specter's first look, 2026-11-29)."
  (let ((lead '()) (rest '()) (begun nil))
    (dolist (m messages)
      (let ((role (obj-get m "role")))
        (cond ((and (equal role "system") (not begun)) (push (obj-get m "content") lead))
              ((equal role "system")
               (let ((c (make-hash-table :test (hash-table-test m))))
                 (maphash (lambda (k v) (setf (gethash k c) v)) m)
                 (setf (gethash "role" c) "user"
                       (gethash "content" c) (let ((x (obj-get m "content")))
                                               (if (stringp x) (format nil "(System note) ~a" x) x)))
                 (push c rest)))
              (t (setf begun t) (push m rest)))))
    (let ((texts (remove-if-not #'stringp (nreverse lead))))
      (append (and texts (list (obj "role" "system" "content" (format nil "~{~a~^~%~%~}" texts))))
              (nreverse rest)))))

(defun %complete (kernel profile messages &key tools on-delta work-id (lane "background") grown)
  "Call PROFILE with MESSAGES (list of objects with role and content).
Returns an object with \"content\", \"tool_calls\" and \"finish_reason\".
With ON-DELTA, streams and calls it with each text fragment as it arrives.
Records provider.call.completed and its spend, or provider.call.failed, and
signals PROVIDER-FAILURE with a class on failure. A reasoning model that
spends its whole output allowance thinking and says nothing is asked again
once with more room (GROWN marks that second ask)."
  (let* ((start (get-internal-real-time))
         (chars (%messages-chars messages))
         (estimate (estimate-tokens (make-string chars :initial-element #\x)))
         (body (json-encode (%with-image-budget profile messages (%with-data-policy profile (obj "model" (provider-profile-model profile)
                                 "messages" (if (provider-profile-local profile) (%system-first messages) messages)
                                 "tools" tools
                                 "max_tokens" (provider-profile-max-tokens profile)
                                 "temperature" (provider-profile-temperature profile)
                                 "reasoning" (provider-profile-reasoning profile)
                                 "stream" (if on-delta t :false)
                                 "usage" (obj "include" t)
                                 ;; Only providers that retain nothing (operator, 2026-11-22, after a
                                 ;; provider OpenRouter routed to was compromised): every request
                                 ;; through OpenRouter requires zero data retention and denies data
                                 ;; collection. With no such provider for a model the call fails,
                                 ;; visibly; it never falls back to one that keeps prompts.
                                 )))))
         (headers (cons (cons "Content-Type" "application/json")
                        (and (provider-profile-secret profile)
                             (list (cons "Authorization" (list :secret (provider-profile-secret profile) "Bearer ~a"))))))
         (content (make-string-output-stream))
         (tool-calls '()) (finish nil) (stream-hold "") (usage (obj)) (stream-error nil)
         (raw '()) (raw-count 0)          ; the last chunks as sent, kept for a failure
         (generation (incf *progress-generation*))
         (output-chars 0) (reasoning-chars 0) (argument-chars 0)
         (first-token-ms nil) (first-content-ms nil)
         (served-by nil) (gen-id nil))
    (labels ((ms () (round (* 1000 (- (get-internal-real-time) start))
                           internal-time-units-per-second))
             (fail (class status reason &optional retry-after)
               (let ((event (append! kernel "provider.call.failed"
                                     (obj "profile" (provider-profile-name profile)
                                          "model" (provider-profile-model profile)
                                          "class" (string-downcase (symbol-name class))
                                          "status" (or status 0)
                                          "reason" (subseq reason 0 (min 300 (length reason)))
                                          "milliseconds" (ms) "work_id" work-id))))
                 ;; What the provider actually sent, so a failure can be read, not guessed.
                 (when *capture-hook*
                   (ignore-errors
                    (funcall *capture-hook* kernel event body
                             (json-encode (obj "failed" reason "finish_reason" (or finish :null) "usage" usage
                                               "raw_stream" (reverse raw)))))))
               (error 'provider-failure :class class :reason reason
                                        :status (or status 0) :retry-after retry-after
                                        :partial (get-output-stream-string content)))
             (progress (&key heartbeat final)
               (when *progress-hook*
                 (ignore-errors
                  (funcall *progress-hook*
                           (obj "generation_id" generation "output_characters" output-chars
                                "reasoning_characters" reasoning-chars
                                "tool_argument_characters" argument-chars
                                "estimated_output_tokens" (ceiling (+ output-chars reasoning-chars argument-chars) 4)
                                "heartbeat" (if heartbeat t :false)
                                "usage" (and final (plusp (hash-table-count usage)) usage))))))
             (take (chunk)
               (let ((err (obj-get chunk "error")))
                 (when err (setf stream-error err)))
               (let ((u (obj-get chunk "usage"))) (when (hash-table-p u) (setf usage u)))
               (let ((pv (obj-get chunk "provider")) (id (obj-get chunk "id")))
                 (when (and (stringp pv) (< 0 (length pv) 80)) (setf served-by pv))
                 (when (and (stringp id) (< 0 (length id) 120)) (setf gen-id id)))
               (let* ((choice (first (obj-get chunk "choices")))
                      (delta (or (obj-get choice "delta") (obj-get choice "message"))))
                 (when choice
                   (let ((text (obj-get delta "content")))
                     (when (and (stringp text) (plusp (length text)))
                       (unless first-token-ms (setf first-token-ms (ms)))
                       (unless first-content-ms (setf first-content-ms (ms)))
                       (write-string text content)
                       (incf output-chars (length text))
                       (when on-delta
                         ;; A tool call written as text is not shown as it
                         ;; streams: it is taken as a call when the turn ends.
                         (let ((shown (%stream-before-tool-call stream-hold text)))
                           (setf stream-hold (cdr shown))
                           (when (plusp (length (car shown))) (funcall on-delta (car shown)))))))
                   ;; Reasoning is counted, never kept or shown (the terminal shows sizes only).
                   (let ((thinking (or (obj-get delta "reasoning") (obj-get delta "reasoning_content"))))
                     (when (and (stringp thinking) (plusp (length thinking)))
                       (unless first-token-ms (setf first-token-ms (ms)))
                       (incf reasoning-chars (length thinking))))
                   (let ((calls (obj-get delta "tool_calls")))
                     (when (consp calls)
                       (unless first-token-ms (setf first-token-ms (ms)))
                       (dolist (c calls)
                         (let ((args (obj-get (obj-get c "function") "arguments")))
                           (when (stringp args) (incf argument-chars (length args)))))
                       (setf tool-calls (merge-tool-call-deltas tool-calls calls))))
                   (when on-delta (progress))
                   (let ((reason (obj-get choice "finish_reason")))
                     (when (stringp reason) (setf finish reason)))))))
      (multiple-value-bind (status response-headers response-body)
          (handler-case
              (apply (provider-profile-transport profile)
                     (format nil "~a/chat/completions" (provider-profile-base-url profile))
                     headers body
                     :timeout (provider-profile-read-timeout profile)
                     :stream-fn (and on-delta
                                     (lambda (data)
                                       (when (stringp data)
                                         (push data raw)
                                         (when (> (incf raw-count) 60) (setf raw (subseq raw 0 60))))
                                       (if (eq data :heartbeat)
                                           (progress :heartbeat t)
                                           (handler-case (take (json-parse data))
                                             (error () (setf stream-error (obj "message" "malformed stream chunk")))))))
                     ;; A local server is called directly, unless it is reached
                     ;; only through the egress proxy, which pins its address.
                     (and (provider-profile-local profile) (not (provider-profile-via-proxy profile))
                          (list :allow-private t)))
            ;; A refused request (no key, wrong host) is configuration: it
            ;; fails visibly rather than retrying. A host not found just now
            ;; is the network, and is retried like any transport failure.
            (egress-refused (e) (fail (if (egress-transient-p e) :transient :source) 0 (egress-reason e)))
            (error (e) (fail :transient 0 (format nil "transport: ~a" e))))
        (unless (eql status 200)
          (let ((retry (%header response-headers "retry-after")))
            (fail (classify-status status) status
                  (format nil "HTTP ~a: ~a" status (or response-body ""))
                  (and retry (ignore-errors (parse-integer (princ-to-string retry)))))))
        (unless on-delta
          (handler-case (take (json-parse response-body))
            (error () (fail :model status "response is not valid JSON"))))
        (when stream-error
          (fail :transient status (format nil "provider error mid-stream: ~a"
                                          (or (obj-get stream-error "message") "unknown"))))
        (let ((text (get-output-stream-string content)))
          (when (null tool-calls)
            (multiple-value-bind (salvaged rest)
                (salvage-text-tool-calls text (and tools (append tools *callable-tool-specs*)))
              (when salvaged
                (setf tool-calls salvaged text rest finish "tool_calls"))))
          (when (and (zerop (length text)) (null tool-calls))
            ;; The provider billed for what it generated, though nothing came of it.
            (let ((microusd (%microusd profile usage (or (obj-get usage "prompt_tokens") 0) (or (obj-get usage "completion_tokens") 0))))
              (when (plusp microusd) (record-spend kernel microusd :work-id work-id :lane lane)))
            ;; Say why it was empty, so a cause can be told from the note:
            ;; out of output tokens on reasoning, or a turn ended with nothing.
            (let* ((completion (obj-get usage "completion_tokens"))
                   (reasoned (obj-get (obj-get usage "completion_tokens_details") "reasoning_tokens"))
                   (why (format nil "empty response (finish: ~a~@[ · ~d completion tokens~]~@[, ~d reasoning~] · ~:d reasoning characters streamed)"
                                (or finish "none") completion reasoned reasoning-chars)))
              ;; Out of room with nothing to show: retried once with more room,
              ;; however the tokens went. Counting only replies that were 90%
              ;; reasoning left one that streamed its tokens under a field we do
              ;; not read failing for good (bead v3-81b).
              (cond ((and (not grown) (equal finish "length")
                          (< (provider-profile-max-tokens profile) *room-to-answer-ceiling*))
                     (handler-case (fail :model status (format nil "~a; retried with ~dx the room" why *room-to-answer-factor*))
                       (provider-failure () nil))
                     (let ((roomier (copy-provider-profile profile)))
                       (setf (provider-profile-max-tokens roomier)
                             (min *room-to-answer-ceiling* (* *room-to-answer-factor* (provider-profile-max-tokens profile))))
                       (return-from %complete
                         (%complete kernel roomier messages :tools tools :on-delta on-delta :work-id work-id :lane lane :grown t))))
                    ;; Ended on its own with nothing said and no call: the model
                    ;; thought it had already acted ("Done. The draft is queued")
                    ;; and stopped (Specter on the local Qwen, v3-az3; Aria on glm,
                    ;; v3-vpp). Asked again once, told it said nothing; the
                    ;; failure stays on the record.
                    ((and (not grown) (equal finish "stop"))
                     (handler-case (fail :model status (format nil "~a; asked again to answer" why))
                       (provider-failure () nil))
                     (return-from %complete
                       (%complete kernel profile (append messages (list (obj "role" "user" "content" +nothing-said-note+)))
                                  :tools tools :on-delta on-delta :work-id work-id :lane lane :grown t)))
                    (t (fail :model status why)))))
          (let* ((prompt (or (obj-get usage "prompt_tokens") 0))
                 (completion (or (obj-get usage "completion_tokens") 0))
                 (cached (let* ((details (obj-get usage "prompt_tokens_details"))
                                (c (or (and (hash-table-p details) (obj-get details "cached_tokens"))
                                       (obj-get usage "cache_read_input_tokens")
                                       (obj-get usage "cached_tokens"))))
                           (and (integerp c) (>= c 0) c)))
                 (total-ms (ms))
                 (microusd (%microusd profile usage prompt completion))
                 (call-payload (%with-served-by served-by gen-id
                                                (obj "profile" (provider-profile-name profile)
                                                     "model" (provider-profile-model profile)
                                                     "estimated_prompt_tokens" estimate
                                                     "prompt_tokens" prompt "completion_tokens" completion
                                                     "prompt_chars" chars "microusd" microusd
                                                     "milliseconds" total-ms "work_id" work-id))))
            (when cached (setf (gethash "cached_prompt_tokens" call-payload) cached))
            (when first-token-ms (setf (gethash "ttft_ms" call-payload) first-token-ms))
            (when first-content-ms (setf (gethash "first_content_ms" call-payload) first-content-ms))
            (let ((call (append! kernel "provider.call.completed" call-payload)))
              (when *capture-hook*
                (funcall *capture-hook* kernel call body
                         (json-encode (obj "content" text "tool_calls" tool-calls
                                           "finish_reason" (or finish "stop") "usage" usage)))))
            (when (plusp microusd)
              (record-spend kernel microusd :work-id work-id :lane lane))
            (when on-delta (progress :final t))
            (obj "content" text "tool_calls" tool-calls "finish_reason" (or finish "stop"))))))))
