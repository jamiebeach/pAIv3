(in-package #:pai-v3.mind)

;;; Personal and payment data never reach a remote model (operator, 2026-11-23:
;;; "assuming breach. It's most important that PII and PCI data is not
;;; exposed"). Zero retention and pinned providers lower the odds; this is what
;;; holds if a provider is breached anyway. At the one place every remote model
;;; call leaves (COMPLETE, and DECIDE for the judges), each detected value in
;;; what is sent is replaced by a stable token:
;;;
;;;   an email address   user_3f9a2c1b07@example.com   (the domain is kept: it
;;;                      says who a sender is, and is not personal by itself)
;;;   a phone number     PHONE_3f9a2c1b07
;;;   a card number      CARD_3f9a2c1b07   (13-19 digits passing Luhn)
;;;   SIN, SSN           ID_3f9a2c1b07
;;;   an IBAN            IBAN_3f9a2c1b07
;;;   an account number  ACCT_3f9a2c1b07   (a number named as an account)
;;;   a one-time code    CODE_3f9a2c1b07   (a number named as a code)
;;;   a key or token     KEY_3f9a2c1b07
;;;
;;; and on the way back, the reply, the tool-call arguments and the streamed
;;; text are restored, so a tool receives the real address and memory and the
;;; ledger keep real values; only the remote model ever sees the token. A token
;;; is a keyed digest of the value (the key lives in the vault and never leaves
;;; it), so it cannot be reversed without the key, and the same value always
;;; reads the same, in every call and across restarts. Local models are sent
;;; values as they are: nothing leaves the machine.
;;;
;;; Not tokenized (the crew's v3-s98 scope, to keep their world readable): names,
;;; places, organisations, and ordinary identifiers (bead ids, commit hashes,
;;; event ids, dates, times, version numbers).

(defparameter +pii-key-secret+ "pii-token-key")
(defvar *pii-local-key* nil "A key for this process alone, when the vault is not open (tests).")

(defun %pii-hmac (message)
  "Hex HMAC of MESSAGE under the vault's token key, made once if missing. The
vault's module loads after this one, so it is called by name."
  (or (ignore-errors
       (unless (member +pii-key-secret+ (uiop:symbol-call :pai-v3.trust :secret-names) :test #'equal)
         ;; Bound to a host that does not exist: this key is never sent anywhere.
         (uiop:symbol-call :pai-v3.trust :set-secret +pii-key-secret+
                           (pai-v3.kernel::sha256-hex (format nil "~a~a~a" (random (expt 2 128) (make-random-state t))
                                                              (get-universal-time) (random (expt 2 128) (make-random-state t))))
                           (list "pii-token-key.invalid")))
       (uiop:symbol-call :pai-v3.trust :secret-hmac +pii-key-secret+ message))
      (progn
        (unless *pii-local-key*
          (setf *pii-local-key* (pai-v3.kernel::sha256-hex (format nil "~a" (random (expt 2 128) (make-random-state t))))))
        (pai-v3.kernel::sha256-hex (concatenate 'string *pii-local-key* message)))))

(defun pii-token (kind value)
  "The token for VALUE of KIND."
  (let ((digest (subseq (%pii-hmac (format nil "~a:~a" kind value)) 0 10)))
    (if (string= kind "EMAIL")
        (format nil "user_~a@~a" digest (subseq value (1+ (position #\@ value))))
        (format nil "~a_~a" kind digest))))

;;; Detection

(defun %digits (s) (remove-if-not #'digit-char-p s))

(defun %luhn-p (digits)
  (let ((sum 0))
    (loop for i from 0 for c across (reverse digits)
          for d = (digit-char-p c)
          do (incf sum (if (oddp i) (let ((x (* 2 d))) (if (> x 9) (- x 9) x)) d)))
    (zerop (mod sum 10))))

(defparameter *pii-patterns*
  ;; (kind regex test): TEST, given the match, says whether it is that kind.
  ;; Order matters: an earlier kind claims its text first.
  (list
   (list "KEY" "(?:sk|pk|rk)_(?:live|test|site|[a-z]{2,8})_[A-Za-z0-9]{16,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}|xox[abpr]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35}" nil)
   (list "EMAIL" "[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}" nil)
   (list "IBAN" "\\b[A-Z]{2}[0-9]{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\\b" nil)
   (list "CARD" "\\b(?:[0-9][ -]?){12,18}[0-9]\\b"
         (lambda (m) (let ((d (%digits m))) (and (<= 13 (length d) 19) (%luhn-p d)))))
   (list "ID" "\\b[0-9]{3}-[0-9]{2}-[0-9]{4}\\b|\\b[0-9]{3}[ -][0-9]{3}[ -][0-9]{3}\\b"
         (lambda (m) (or (= 9 (length (%digits m))))))
   (list "PHONE" "(?:\\+[0-9]{1,3}[ .-]?)?\\(?\\b[0-9]{3}\\)?[ .-][0-9]{3}[ .-][0-9]{4}\\b|\\+[0-9]{1,3}[ .-]?[0-9]{2,4}(?:[ .-]?[0-9]{2,4}){2,4}\\b"
         (lambda (m) (<= 10 (length (%digits m)) 15)))))

(defparameter *pii-labelled*
  ;; A number named as an account or a code: the label stays, the number goes.
  (list (list "ACCT" "(?i)\\b(?:account|acct|a/c|member|policy|customer|client|card ending|transit|institution|routing|sort code)(?:\\s*(?:no\\.?|number|num|#|id))?\\s*[:#]?\\s*([0-9][0-9 -]{3,22}[0-9])")
        (list "CODE" "(?i)\\b(?:code|otp|passcode|pass code|pin|verification|one-time|one time|security code|2fa|mfa|do not share|don't share)\\b[^0-9\\n]{0,30}?\\b([0-9]{4,8})\\b")
        ;; The number first: "3006 is your one-time code" (the Nov 4-5 mail).
        (list "CODE" "(?i)\\b([0-9]{4,8})\\b(?=[^0-9\\n]{0,40}\\b(?:code|otp|passcode|pin)\\b)")))

(defun %pii-spans (text)
  "Non-overlapping (start end kind) spans of TEXT to tokenize, in order."
  (let ((spans '()))
    (flet ((free-p (s e) (notany (lambda (x) (and (< s (second x)) (> e (first x)))) spans)))
      (dolist (p *pii-patterns*)
        (destructuring-bind (kind regex test) p
          (cl-ppcre:do-matches (s e regex text)
            (when (and (free-p s e) (or (null test) (funcall test (subseq text s e))))
              (push (list s e kind) spans)))))
      (dolist (p *pii-labelled*)
        (destructuring-bind (kind regex) p
          (cl-ppcre:do-scans (ms me rs re regex text)
            (declare (ignore ms me))
            (let ((s (aref rs 0)) (e (aref re 0)))
              (when (and s (free-p s e) (>= (length (%digits (subseq text s e))) 4))
                (push (list s e kind) spans)))))))
    (sort spans #'< :key #'first)))

(defun tokenize-pii (text map)
  "TEXT with each detected value replaced by its token; MAP (token -> value)
gains each one."
  (if (not (and (stringp text) (plusp (length text))))
      text
      (let ((spans (%pii-spans text)))
        (if (null spans)
            text
            (with-output-to-string (o)
              (let ((at 0))
                (dolist (sp spans)
                  (destructuring-bind (s e kind) sp
                    (let* ((value (subseq text s e)) (token (pii-token kind value)))
                      (setf (gethash token map) value)
                      (write-string text o :start at :end s)
                      (write-string token o)
                      (setf at e))))
                (write-string text o :start at)))))))

(defparameter +pii-token-regex+
  "user_[0-9a-f]{10}@[A-Za-z0-9.-]+[A-Za-z]|(?:PHONE|CARD|ID|IBAN|ACCT|CODE|KEY|EMAIL)_[0-9a-f]{10}")

(defun restore-pii (text map)
  "TEXT with each token in MAP put back to its value."
  (if (not (and (stringp text) (plusp (length text)) (plusp (hash-table-count map))))
      text
      (cl-ppcre:regex-replace-all
       +pii-token-regex+ text
       (lambda (match &rest regs) (declare (ignore regs)) (or (gethash match map) match))
       :simple-calls t)))

;;; Messages and replies

(defun %copy-obj (h)
  (let ((out (make-hash-table :test 'equal)))
    (maphash (lambda (k v) (setf (gethash k out) v)) h)
    out))

(defun %tokenize-message (m map)
  (let ((out (%copy-obj m)))
    (let ((c (obj-get m "content")))
      (setf (gethash "content" out)
            (cond ((stringp c) (tokenize-pii c map))
                  ((consp c) (mapcar (lambda (part)
                                       (if (and (hash-table-p part) (stringp (obj-get part "text")))
                                           (let ((p (%copy-obj part)))
                                             (setf (gethash "text" p) (tokenize-pii (obj-get part "text") map))
                                             p)
                                           part))
                                     c))
                  (t c))))
    (let ((calls (obj-get m "tool_calls")))
      (when (consp calls)
        (setf (gethash "tool_calls" out)
              (mapcar (lambda (call)
                        (let* ((c (%copy-obj call)) (f (obj-get call "function")))
                          (when (hash-table-p f)
                            (let ((nf (%copy-obj f)))
                              (setf (gethash "arguments" nf) (tokenize-pii (obj-get f "arguments") map)
                                    (gethash "function" c) nf)))
                          c))
                      calls))))
    out))

(defun tokenize-messages (messages map)
  (mapcar (lambda (m) (if (hash-table-p m) (%tokenize-message m map) m)) messages))

(defun restore-reply (reply map)
  "REPLY (content, tool_calls) with its tokens restored."
  (when (and (hash-table-p reply) (plusp (hash-table-count map)))
    (setf (gethash "content" reply) (restore-pii (obj-get reply "content") map))
    (setf (gethash "tool_calls" reply)
          (mapcar (lambda (call)
                    (let ((f (obj-get call "function")))
                      (when (and (hash-table-p f) (stringp (obj-get f "arguments")))
                        (setf (gethash "arguments" f) (restore-pii (obj-get f "arguments") map)))
                      call))
                  (obj-get reply "tool_calls"))))
  reply)

(defparameter +pii-partial-tail+
  ;; What could be the start of a token at the end of a streamed piece: held
  ;; back until the next piece shows whether it is one.
  "(?:user_[0-9a-f]{0,10}(?:@[A-Za-z0-9.-]*)?|(?:PHONE|CARD|ID|IBAN|ACCT|CODE|KEY|EMAIL|P|C|I|A|K|E|PH|PHO|PHON|CA|CAR|IB|IBA|AC|ACC|CO|COD|KE|EM|EMA|EMAI|u|us|use|user)(?:_[0-9a-f]{0,10})?)$")

(defun restoring-delta (on-delta map)
  "ON-DELTA wrapped so streamed text arrives restored, holding back a tail that
may be a token split across pieces. Returns (values wrapped flush)."
  (let ((pending ""))
    (values
     (lambda (text)
       (let* ((all (concatenate 'string pending text))
              (tail (cl-ppcre:scan +pii-partial-tail+ all))
              (cut (or tail (length all))))
         (setf pending (subseq all cut))
         (let ((ready (subseq all 0 cut)))
           (when (plusp (length ready)) (funcall on-delta (restore-pii ready map))))))
     (lambda ()
       (when (plusp (length pending))
         (let ((rest (restore-pii pending map)))
           (setf pending "")
           (funcall on-delta rest)))))))

(defun tokenize-json-strings (value map)
  "VALUE (a decoded JSON tree) with every string in it tokenized."
  (cond ((stringp value) (tokenize-pii value map))
        ((hash-table-p value)
         (let ((out (make-hash-table :test 'equal)))
           (maphash (lambda (k v) (setf (gethash k out) (tokenize-json-strings v map))) value)
           out))
        ((consp value) (mapcar (lambda (v) (tokenize-json-strings v map)) value))
        ((and (vectorp value) (not (stringp value))) (map 'vector (lambda (v) (tokenize-json-strings v map)) value))
        (t value)))

;;; The boundary

(defun complete (kernel profile messages &key tools on-delta work-id (lane "background") grown)
  "Call PROFILE with MESSAGES (see %COMPLETE). To a remote model, personal and
payment data go as tokens and come back restored: in the reply, its tool-call
arguments and the streamed text. A local model is sent values as they are."
  (if (provider-profile-local profile)
      (%complete kernel profile messages :tools tools :on-delta on-delta :work-id work-id :lane lane :grown grown)
      (let ((map (make-hash-table :test 'equal)))
        (let ((sent (tokenize-messages messages map)))
          (multiple-value-bind (delta flush) (if (and on-delta (plusp (hash-table-count map)))
                                                 (restoring-delta on-delta map)
                                                 (values on-delta nil))
            (let ((reply (%complete kernel profile sent :tools tools :on-delta delta :work-id work-id :lane lane :grown grown)))
              (when flush (funcall flush))
              (restore-reply reply map)))))))
