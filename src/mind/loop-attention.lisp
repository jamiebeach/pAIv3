(in-package #:pai-v3.mind)

;;; One-loop declarative attention substrate (docs/design/one-loop.md, stage 2b;
;;; Kimi's declarative-policy rule: one decision point, many declarative policies).
;;;
;;; STRICT BOUNDARY: This file holds ZERO domain knowledge — no room, chat,
;;; docket, concern, or mail branches. Use-case knowledge lives at the edges:
;;; integrations register declarative focus policies (define-focus-policy) and
;;; candidate sources (define-candidate-source). The loop collects generic
;;; candidates, calls ATTENTION-CHOOSE, and executes the winner.
;;;
;;; Starvation is observable (Aria, 2026-12-05): every deferred candidate is
;;; recorded in a bounded per-agent RAM scratch table with its reason and wait
;;; duration (attention-deferred-report).

(defstruct focus-policy
  (name "" :type string)
  (priority 50 :type integer)
  (concurrency-group nil)
  (max-concurrent 1 :type integer)
  (model-route nil)
  (context-recipe nil)
  (allowed-capabilities nil)
  (max-model-calls nil)
  (max-recursion-depth nil)
  (cost-limit nil)
  (wall-clock-limit nil)
  (preemption-policy :allow)
  (cost-account-ref nil)
  (in-flight-fn nil)
  (budget-fn nil))

(defstruct focus-candidate
  (id "" :type string)
  (policy-ref "" :type string)
  (resume-ref nil)
  (priority 0 :type integer)
  (salience 0.5d0 :type double-float)
  (not-before nil)
  (deadline nil)
  (submitted-at 0 :type integer)
  (interruptibility :allow)
  (audience-ref nil)
  (evidence-refs nil)
  (cost-estimate 0.0d0 :type double-float)
  (execute-fn nil))

(defvar *focus-policies-lock* (bt:make-lock "focus-policies"))
(defvar *focus-policies* (make-hash-table :test #'equal)
  "Policy name -> focus-policy struct.")

(defvar *candidate-sources-lock* (bt:make-lock "candidate-sources"))
(defvar *candidate-sources* (make-hash-table :test #'equal)
  "Source name -> (lambda (kernel now) -> list of focus-candidate).")

(defvar *attention-deferred-lock* (bt:make-lock "attention-deferred"))
(defvar *attention-deferred* (make-hash-table :test #'equal)
  "Agent id -> bounded list of deferred candidate plists (:id :policy :reason :since :waited-s).")
(defparameter +attention-deferred-max+ 32)

(defun register-focus-policy (name &key (priority 50) concurrency-group (max-concurrent 1)
                                     model-route context-recipe allowed-capabilities
                                     max-model-calls max-recursion-depth cost-limit
                                     wall-clock-limit (preemption-policy :allow)
                                     cost-account-ref in-flight-fn budget-fn)
  "Register a declarative execution envelope NAME. Replacing an existing name updates it."
  (unless (and (stringp name) (plusp (length name)))
    (error "Focus policy name must be a non-empty string"))
  (let ((pol (make-focus-policy
              :name name
              :priority (or priority 50)
              :concurrency-group concurrency-group
              :max-concurrent (max 1 (or max-concurrent 1))
              :model-route model-route
              :context-recipe context-recipe
              :allowed-capabilities allowed-capabilities
              :max-model-calls max-model-calls
              :max-recursion-depth max-recursion-depth
              :cost-limit cost-limit
              :wall-clock-limit wall-clock-limit
              :preemption-policy (or preemption-policy :allow)
              :cost-account-ref cost-account-ref
              :in-flight-fn in-flight-fn
              :budget-fn budget-fn)))
    (bt:with-lock-held (*focus-policies-lock*)
      (setf (gethash name *focus-policies*) pol))
    pol))

(defmacro define-focus-policy (name &rest args)
  "Declaratively register a named focus execution policy."
  `(register-focus-policy ,name ,@args))

(defun find-focus-policy (name &optional (policies *focus-policies*))
  "Look up focus policy NAME in POLICIES (defaults to global registry)."
  (cond ((hash-table-p policies)
         (if (eq policies *focus-policies*)
             (bt:with-lock-held (*focus-policies-lock*) (gethash name policies))
             (gethash name policies)))
        ((listp policies)
         (find name policies :key #'focus-policy-name :test #'equal))
        (t nil)))

(defun register-candidate-source (name fn)
  "Register candidate producer NAME: FN is (lambda (kernel now) -> list of focus-candidate)."
  (unless (and (stringp name) (plusp (length name)) (functionp fn))
    (error "Candidate source requires non-empty name and function"))
  (bt:with-lock-held (*candidate-sources-lock*)
    (setf (gethash name *candidate-sources*) fn))
  name)

(defun unregister-candidate-source (name)
  (bt:with-lock-held (*candidate-sources-lock*)
    (remhash name *candidate-sources*)))

(defmacro define-candidate-source (name (kernel now) &body body)
  "Register a domain integration that submits generic focus-candidates to the loop."
  `(register-candidate-source ,name (lambda (,kernel ,now) ,@body)))

(defun collect-focus-candidates (kernel &key (now (now)))
  "Poll all registered candidate sources and return a flat list of focus-candidates."
  (let ((fns (bt:with-lock-held (*candidate-sources-lock*)
               (loop for fn being the hash-values of *candidate-sources* collect fn)))
        (out '()))
    (dolist (fn fns)
      (let ((cands (ignore-errors (funcall fn kernel now))))
        (when (listp cands)
          (dolist (c cands)
            (when (focus-candidate-p c)
              (push c out))))))
    (nreverse out)))

(defun %in-flight-count (group in-flight-groups policy kernel)
  "How many executions are currently active in CONCURRENCY-GROUP."
  (let ((from-map (and group (hash-table-p in-flight-groups)
                       (or (gethash group in-flight-groups) 0)))
        (from-fn (when (and policy (focus-policy-in-flight-fn policy) kernel)
                   (let ((v (ignore-errors (funcall (focus-policy-in-flight-fn policy) kernel))))
                     (cond ((integerp v) v)
                           (v 1)
                           (t 0))))))
    (max (or from-map 0) (or from-fn 0))))

(defun %budget-ok-p (policy candidate kernel now)
  "Check declarative cost-limit and optional budget-fn; returns (values ok-p reason)."
  (let ((limit (focus-policy-cost-limit policy))
        (est (focus-candidate-cost-estimate candidate)))
    (when (and (realp limit) (realp est) (> est limit))
      (return-from %budget-ok-p (values nil "cost-limit"))))
  (let ((bfn (focus-policy-budget-fn policy)))
    (when (and bfn kernel)
      (multiple-value-bind (ok reason)
          (ignore-errors (funcall bfn kernel candidate policy now))
        (unless ok
          (return-from %budget-ok-p (values nil (or reason "budget")))))))
  (values t nil))

(defun %candidate-better-p (a pa b pb)
  "Deterministic strict ordering for eligible focus candidates:
1. policy priority DESC
2. candidate priority DESC
3. salience DESC
4. submitted-at ASC (oldest first, prevents starvation)
5. candidate id ASC (tie-break)."
  (let ((p1 (focus-policy-priority pa))
        (p2 (focus-policy-priority pb)))
    (cond ((/= p1 p2) (> p1 p2))
          ((/= (focus-candidate-priority a) (focus-candidate-priority b))
           (> (focus-candidate-priority a) (focus-candidate-priority b)))
          ((/= (focus-candidate-salience a) (focus-candidate-salience b))
           (> (focus-candidate-salience a) (focus-candidate-salience b)))
          ((/= (focus-candidate-submitted-at a) (focus-candidate-submitted-at b))
           (< (focus-candidate-submitted-at a) (focus-candidate-submitted-at b)))
          (t (string< (focus-candidate-id a) (focus-candidate-id b))))))

(defun attention-choose (candidates now &key (policies *focus-policies*) in-flight-groups kernel)
  "Pure single decision point over generic focus-candidates.
Enforces deadlines, not-before, concurrency groups, and declarative policy
budgets without any domain knowledge.
Returns (values chosen deferred-list) where CHOSEN is the winning focus-candidate
(or NIL) and DEFERRED-LIST is a list of plists (:id :policy :reason :since :waited-s)."
  (let ((eligible '())
        (deferred '()))
    (flet ((defer (c reason)
             (let ((sub (or (focus-candidate-submitted-at c) now)))
               (push (list :id (focus-candidate-id c)
                           :policy (focus-candidate-policy-ref c)
                           :reason reason
                           :since sub
                           :waited-s (max 0 (- now sub)))
                     deferred))))
      (dolist (c candidates)
        (let ((pol (find-focus-policy (focus-candidate-policy-ref c) policies)))
          (cond
            ((null pol)
             (defer c "unknown-policy"))
            ((and (integerp (focus-candidate-deadline c))
                  (< (focus-candidate-deadline c) now))
             (defer c "expired"))
            ((and (integerp (focus-candidate-not-before c))
                  (> (focus-candidate-not-before c) now))
             (defer c "not-before"))
            ((let ((grp (focus-policy-concurrency-group pol)))
               (and grp (>= (%in-flight-count grp in-flight-groups pol kernel)
                            (focus-policy-max-concurrent pol))))
             (defer c (format nil "concurrency-busy:~a" (focus-policy-concurrency-group pol))))
            (t
             (multiple-value-bind (ok why) (%budget-ok-p pol c kernel now)
               (if ok
                   (push (cons c pol) eligible)
                   (defer c (or why "budget")))))))))
    (if (null eligible)
        (values nil (nreverse deferred))
        (let* ((sorted (sort eligible (lambda (x y) (%candidate-better-p (car x) (cdr x) (car y) (cdr y)))))
               (winner (caar sorted)))
          (dolist (loser (rest sorted))
            (let* ((c (car loser))
                   (sub (or (focus-candidate-submitted-at c) now)))
              (push (list :id (focus-candidate-id c)
                          :policy (focus-candidate-policy-ref c)
                          :reason "outranked"
                          :since sub
                          :waited-s (max 0 (- now sub)))
                    deferred)))
          (values winner (nreverse deferred))))))

(defun record-attention-deferred (kernel deferred)
  "Store latest deferred candidates for observability (RAM scratch, bounded)."
  (when kernel
    (let ((aid (kernel-agent-id kernel))
          (trimmed (subseq deferred 0 (min (length deferred) +attention-deferred-max+))))
      (bt:with-lock-held (*attention-deferred-lock*)
        (setf (gethash aid *attention-deferred*) trimmed)))))

(defun attention-deferred-report (kernel)
  "Return the latest deferred candidate records as objs (for starvation visibility)."
  (let ((rows (bt:with-lock-held (*attention-deferred-lock*)
                (copy-list (gethash (kernel-agent-id kernel) *attention-deferred*)))))
    (mapcar (lambda (d)
              (obj "id" (getf d :id)
                   "policy" (getf d :policy)
                   "reason" (getf d :reason)
                   "since" (iso8601 (getf d :since))
                   "waited_s" (getf d :waited-s)))
            rows)))
