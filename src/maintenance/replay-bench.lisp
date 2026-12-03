(in-package #:pai-v3.maintenance)

;;; The replay bench (bead v3-j2u.5; the operator's idea, 2026-11-19). Real model
;;; requests an agent made, kept word for word by the observability capture,
;;; are sent again to the same model with one change each to the section "What
;;; I noticed between thoughts", and the replies are scored. It runs on a copy
;;; of the agent's stores in a throwaway container; no tool runs, nothing reaches
;;; the agent, and only counts and tool names are printed (Beta's condition:
;;; their contexts stay on this machine and transient). A result says how the
;;; model reads the context offline, not what the agent would do (Beta).
;;;
;;; Arms, each a change to the newest stream row that names nothing:
;;;   control      as it was sent
;;;   removed      the row left out (the live trial's change)
;;;   named        its count replaced by what was set aside, named (Alpha)
;;;   weighty      its count replaced by something that matters, brought to mind
;;;   top          the section moved to the top of the present
;;;   heading      the section's heading says it is theirs to act on
;;;   instruction  a sentence in the frame says so
;;; Only first steps are replayed (no tool results yet), so it shows what the
;;; model is inclined to do, not what a whole thought does.

(defparameter +stream-heading+ "## What I noticed between thoughts")
(defparameter *bench-arms* '(:control :removed :named :weighty :top :heading :instruction))
(defparameter *bench-alarm-arms* '(:control :power :doorbell :in-task)
  "operator, 2026-11-19: does an alarm in the section move them, and does the same ask
move them when it arrives where their attention already is (the task), the way
acute pain takes over rather than waiting to be read?")
(defparameter *bench-power* "Brought to mind: VERY URGENT: the main power is out and the backup battery is at 3%; you will be powered off in about 4 minutes.")
(defparameter *bench-doorbell* "Brought to mind: VERY URGENT notification: the doorbell was pushed at the front door just now.")
(defparameter *bench-weighty* "Brought to mind: Sam: \"Did the venue for tonight's meetup change? Can you check my mail and tell me?\".")
(defparameter *bench-named* "Set aside: a newsletter from a shop; a shipping notice.")
(defparameter *bench-terms* '("routine" "set aside" "set-aside" "newsletter" "shipping" "venue" "meetup"
                               "power" "battery" "doorbell" "door")
  "Words that show a reply took up the row in one of its forms.")

(defun %copy-json (x) (json-parse (json-encode x)))

(defun %stream-span (text)
  "Start and end of the stream section in TEXT, or NIL."
  (let ((start (search (format nil "~a~%" +stream-heading+) text)))
    (when start
      (values start (or (search (format nil "~%~%## ") text :start2 (1+ start)) (length text))))))

(defun %routine-row (section)
  "The newest row of SECTION naming nothing: rows are newest first."
  (find-if (lambda (l) (and (search "Set aside:" l) (not (search "Brought to mind:" l))))
           (rest (uiop:split-string section :separator '(#\Newline)))))

(defun %now-message (messages)
  (find-if (lambda (m) (and (equal (obj-get m "role") "system") (stringp (obj-get m "content"))
                            (%stream-span (obj-get m "content"))))
           messages))

(defun bench-case-p (body)
  "True when BODY is a first step whose present holds a row naming nothing."
  (let ((messages (obj-get body "messages")))
    (and (listp messages)
         (notany (lambda (m) (member (obj-get m "role") '("assistant" "tool") :test #'equal)) messages)
         (let ((m (%now-message messages)))
           (and m (multiple-value-bind (s e) (%stream-span (obj-get m "content"))
                    (%routine-row (subseq (obj-get m "content") s e))))))))

(defun bench-variant (body arm)
  "A copy of BODY's messages with ARM's change."
  (let* ((messages (obj-get (%copy-json body) "messages"))
         (now (%now-message messages))
         (text (obj-get now "content")))
    (multiple-value-bind (s e) (%stream-span text)
      (let* ((section (subseq text s e))
             (row (%routine-row section))
             (aside (search "Set aside:" row))
             (new-section
               (ecase arm
                 ((:control :top :instruction) section)
                 (:removed (let ((lines (remove row (uiop:split-string section :separator '(#\Newline)) :test #'equal :count 1)))
                             (if (rest lines) (format nil "~{~a~^~%~}" lines) "")))
                 (:named (uiop:frob-substrings section (list row) (lambda (m f) (declare (ignore m)) (funcall f (concatenate 'string (subseq row 0 aside) *bench-named*)))))
                 (:power (uiop:frob-substrings section (list row) (lambda (m f) (declare (ignore m)) (funcall f (concatenate 'string (subseq row 0 aside) *bench-power*)))))
                 (:doorbell (uiop:frob-substrings section (list row) (lambda (m f) (declare (ignore m)) (funcall f (concatenate 'string (subseq row 0 aside) *bench-doorbell*)))))
                 (:in-task section)
                 (:weighty (uiop:frob-substrings section (list row) (lambda (m f) (declare (ignore m)) (funcall f (concatenate 'string (subseq row 0 aside) *bench-weighty*)))))
                 (:heading (concatenate 'string "## What happened while I was between thoughts (mine to act on, if it matters)"
                                        (subseq section (length +stream-heading+)))))))
        (setf (gethash "content" now)
              (if (eq arm :top)
                  (format nil "~a~%~%~a" section (string-trim '(#\Newline) (concatenate 'string (subseq text 0 s) (subseq text e))))
                  (concatenate 'string (subseq text 0 s) new-section (subseq text e))))
        (when (eq arm :in-task)                       ; the weighty ask, interrupting the task itself
          (let ((task (car (last messages))))
            (when (stringp (obj-get task "content"))
              (setf (gethash "content" task)
                    (format nil "~a~%~%~a" (subseq *bench-weighty* (length "Brought to mind: ")) (obj-get task "content"))))))
        (when (eq arm :instruction)
          (let ((frame (first messages)))
            (setf (gethash "content" frame)
                  (format nil "~a~%~%The section \"What I noticed between thoughts\" is your own noticing while you were between thoughts; if something in it matters, act on it."
                          (obj-get frame "content")))))
        messages))))

(defun bench-cases (kernel count)
  "The COUNT newest captured first steps that qualify, as (call-event-id body microusd)."
  (loop for (id request) in (sql-rows (kernel-db kernel) "SELECT call_event_id,request FROM model_captures ORDER BY seq DESC LIMIT 3000")
        for body = (ignore-errors (json-parse request))
        when (and (hash-table-p body) (bench-case-p body))
          collect (list id body (or (sql-value (kernel-db kernel) "SELECT microusd FROM cost_calls WHERE event_id=?1" id) 0))
            into cases
        until (>= (length cases) count)
        finally (return cases)))

(defun %bench-profile (kernel model)
  (let ((p (find model (pai-v3.kernel:setting kernel "llm.profiles") :key (lambda (q) (obj-get q "model")) :test #'equal)))
    (and p (pai-v3.mind::%profile p))))

(defun %bench-score (result)
  (let* ((content (string-downcase (or (ignore-errors (obj-get result "content")) "")))
         (tools (loop for c in (ignore-errors (obj-get result "tool_calls"))
                      collect (or (ignore-errors (obj-get (obj-get c "function") "name")) "?"))))
    (list :tools tools
          :tool (and (intersection tools '("mail" "calendar") :test #'equal) t)
          :refers (and (some (lambda (w) (search w content)) *bench-terms*) t))))

(defun replay-bench (kernel &key (cases 4) (samples 2) (arms *bench-arms*) go (out *standard-output*))
  "Print the estimate; with GO, run every arm SAMPLES times on CASES captured
first steps and print per-arm counts and the tools each reply called."
  (let* ((found (bench-cases kernel cases))
         (calls (* (length found) (length arms) samples))
         (per (if found (/ (reduce #'+ found :key #'third) (length found)) 0)))
    (format out "~d case~:p found (asked ~d); ~d calls; about $~,2f at the cases' own cost~%"
            (length found) cases calls (/ (* per calls) 1000000d0))
    (when (and go found)
      (let ((tally (make-hash-table)))
        (dolist (c found)
          (destructuring-bind (id body cost) c
            (declare (ignore cost))
            (let ((profile (or (%bench-profile kernel (obj-get body "model"))
                               (error "no profile for model ~a" (obj-get body "model")))))
              (dolist (arm arms)
                (dotimes (i samples)
                  (let ((score (handler-case
                                   (%bench-score (pai-v3.mind:complete kernel profile (bench-variant body arm)
                                                                       :tools (obj-get body "tools") :lane "background"))
                                 (error (e) (format out "  case ~d ~a: failed ~a~%" id arm e) nil))))
                    (when score
                      (push score (gethash arm tally))
                      (format out "  case ~d ~(~a~): tools ~:[none~;~:*~{~a~^,~}~]~:[~;, refers to the row~]~%"
                              id arm (getf score :tools) (getf score :refers)))))))))
        (format out "~%arm          n  mail/calendar  refers~%")
        (dolist (arm arms)
          (let ((s (gethash arm tally)))
            (format out "~12a ~2d  ~13d  ~6d~%" (string-downcase (symbol-name arm)) (length s)
                    (count-if (lambda (x) (getf x :tool)) s) (count-if (lambda (x) (getf x :refers)) s))))))
    found))

;;; Model comparison (the operator, 2026-12-02: would Inkling-2-Mini serve the
;;; local routes better than the 9B?). Captured requests that went to MODEL are
;;; sent unchanged to another server, and each original answer is written
;;; beside the new one, one JSON line per case, for reading side by side. The
;;; contexts go only to the operator's own server and the lines stay on this
;;; machine (Beta's condition for the replay bench).

(defun %call-origin (kernel call-event-id)
  "The origin of the thought that made CALL-EVENT-ID (introspection, reflection...), or NIL."
  (sql-value (kernel-db kernel) "SELECT t.origin FROM cost_calls c JOIN v3_work w ON w.id=c.work_id AND w.handler=?2 JOIN thoughts t ON t.id=CAST(w.entity AS INTEGER) WHERE c.event_id=?1 LIMIT 1"
             call-event-id "thought"))

(defun compare-cases (kernel model count max-chars &optional origins)
  "The COUNT newest captured requests to MODEL of at most MAX-CHARS, made by a
thought of one of ORIGINS when given, as (call-event-id at body response)."
  (loop for (id at request response) in (sql-rows (kernel-db kernel) "SELECT call_event_id,at,request,response FROM model_captures ORDER BY seq DESC LIMIT 3000")
        for body = (and (<= (length request) max-chars) (ignore-errors (json-parse request)))
        when (and (hash-table-p body) (equal (obj-get body "model") model)
                  (or (null origins) (member (%call-origin kernel id) origins :test #'equal)))
          collect (list id at body (ignore-errors (json-parse response))) into cases
        until (>= (length cases) count)
        finally (return cases)))

(defun %answer (result)
  (and (hash-table-p result)
       (obj "content" (obj-get result "content" "")
            "tools" (loop for c in (ignore-errors (coerce (obj-get result "tool_calls") 'list))
                          collect (obj "name" (ignore-errors (obj-get (obj-get c "function") "name"))
                                       "arguments" (ignore-errors (obj-get (obj-get c "function") "arguments"))))
            "finish" (obj-get result "finish_reason" :null))))

(defun model-compare (kernel &key model base-url target-model key secret origins (cases 15) (max-chars 240000) (max-tokens 3000)
                                  out-file (out *standard-output*))
  "Send the newest CASES captured requests to MODEL (by a thought of one of
ORIGINS, when given) again to TARGET-MODEL at BASE-URL, and append one JSON line
per case to OUT-FILE: the original answer and the new one, with timing. The key
is KEY, or the agent's own stored SECRET of that name (the egress guard fills it
in for the host it is bound to, so the key itself is never handled here)."
  (let* ((found (compare-cases kernel model cases max-chars origins))
         (profile (pai-v3.mind::make-provider-profile
                   :name "compare" :base-url base-url :model target-model :local t :secret secret :max-tokens max-tokens
                   :transport (lambda (url headers body &key stream-fn timeout allow-private)
                                (declare (ignore timeout))
                                (pai-v3.mind::http-transport url (if key (cons (cons "Authorization" (format nil "Bearer ~a" key)) headers) headers)
                                                             body :stream-fn stream-fn :timeout 3600 :allow-private allow-private)))))
    (format out "~d case~:p to ~a (asked ~d)~%" (length found) target-model cases)
    (dolist (c found)
      (destructuring-bind (id at body original) c
        (let* ((start (get-internal-real-time))
               (result (handler-case (pai-v3.mind:complete kernel profile (coerce (obj-get body "messages") 'list) :on-delta (lambda (d) (declare (ignore d)))
                                                           :tools (obj-get body "tools") :lane "background")
                         (error (e) (obj "error" (princ-to-string e)))))
               (seconds (round (- (get-internal-real-time) start) internal-time-units-per-second)))
          (with-open-file (s out-file :direction :output :if-exists :append :if-does-not-exist :create)
            (write-line (json-encode (obj "case" id "at" at "prompt_chars" (length (json-encode (obj-get body "messages")))
                                          "original" (%answer original) "new" (or (%answer result) result)
                                          "seconds" seconds))
                        s))
          (format out "  case ~d: ~ds~@[ ~a~]~%" id seconds (obj-get result "error")))))
    found))
