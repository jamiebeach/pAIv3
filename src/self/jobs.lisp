(in-package #:pai-v3.self)

;;; Her own jobs (the operator, 2026-11-25; bead v3-3uk). A thought that has taken in
;;; outside content (mail, calendar, a web page, forum posts) may not run code,
;;; so instructions hidden in an email cannot reach the shell. That left the
;;; 06:30 brief, which reads mail first, unable to read her holdings file or
;;; draw its chart. Rather than anyone writing special jobs for her, she saves
;;; her own: in a thought that has taken in no outside content she writes a
;;; script and names it, and from then on any thought, including one that has
;;; read mail, may run it by name. Running takes no arguments, so outside text
;;; can at most start a job she wrote while clean; it can never write or change
;;; one. Every save and retirement is on the ledger, and the operator can see
;;; the list (peek what=jobs).

(defparameter *job-most* 24 "How many jobs an agent may keep.")
(defparameter *job-script-most* 6000 "The longest script, in characters.")

(define-event-type "job.saved"
  :schema (("name" :string) ("description" :string) ("script" :string) ("thought_id" :integer :optional)))
(define-event-type "job.retired"
  :schema (("name" :string) ("reason" :string)))

(define-projection "agent_jobs"
  :kind :inline
  :consumes ("job.saved" "job.retired")
  :tables ("CREATE TABLE IF NOT EXISTS agent_jobs (name TEXT PRIMARY KEY, description TEXT NOT NULL, script TEXT NOT NULL, saved_at TEXT NOT NULL, thought_id INTEGER, retired_at TEXT, retired_reason TEXT)")
  :entity (lambda (e) (pai-v3.kernel:obj-get (pai-v3.kernel:event-payload e) "name"))
  :reduce (lambda (db e)
            (let ((p (pai-v3.kernel:event-payload e)))
              (flet ((f (k) (pai-v3.kernel:obj-get p k)))
                (if (string= (pai-v3.kernel:event-type e) "job.saved")
                    (pai-v3.kernel:sql-exec db "INSERT INTO agent_jobs(name,description,script,saved_at,thought_id) VALUES(?1,?2,?3,?4,?5) ON CONFLICT(name) DO UPDATE SET description=excluded.description,script=excluded.script,saved_at=excluded.saved_at,thought_id=excluded.thought_id,retired_at=NULL,retired_reason=NULL"
                                            (f "name") (f "description") (f "script") (pai-v3.kernel:event-at e) (f "thought_id"))
                    (pai-v3.kernel:sql-exec db "UPDATE agent_jobs SET retired_at=?2,retired_reason=?3 WHERE name=?1"
                                            (f "name") (pai-v3.kernel:event-at e) (f "reason")))))))

(defun %job-name-p (name)
  (and (stringp name) (< 0 (length name) 41)
       (every (lambda (c) (or (lower-case-p c) (digit-char-p c) (char= c #\-))) name)
       (alpha-char-p (char name 0))))

(defun agent-jobs (kernel)
  "Her jobs in use, as (name description saved_at)."
  (pai-v3.kernel:sql-rows (pai-v3.kernel:kernel-db kernel)
                          "SELECT name,description,saved_at FROM agent_jobs WHERE retired_at IS NULL ORDER BY name LIMIT 100"))

(defun %clean-thought-p (kernel thought-id)
  (let ((th (and thought-id (pai-v3.mind:thought-row kernel thought-id))))
    (or (null th) (not (pai-v3.mind::outside-content-p kernel th)))))

(defparameter +job-not-clean+
  "Not saved: this thought has taken in outside content (mail, calendar, a web page or forum posts), so it may run your jobs but not write or change one. Save or change a job in a thought of your own that has read no outside text (your quiet time, or a docket or concern step), from your own notes.")

(pai-v3.mind:define-tool "job"
  :description "Your own saved jobs: scripts you write once and run by name, even in a thought that has read mail or the web, where shell is not offered. action save (name: lowercase letters, digits and dashes; description: what it does, in a line; script: the bash it runs in your workspace, exactly as you would give shell) only in a thought that has taken in no outside content; run (name) any time, with no arguments, so outside text can only start what you wrote while clean; list; show (name): its script; retire (name, reason). Use it for a step a recurring run needs, such as reading your holdings file and drawing the chart for the brief."
  :summary "Save a script as a named job, and run it by name anywhere."
  :parameters (pai-v3.kernel:obj "type" "object"
                                 "properties" (pai-v3.kernel:obj "action" (pai-v3.kernel:obj "type" "string" "enum" (list "save" "run" "list" "show" "retire"))
                                                                 "name" (pai-v3.kernel:obj "type" "string")
                                                                 "description" (pai-v3.kernel:obj "type" "string")
                                                                 "script" (pai-v3.kernel:obj "type" "string")
                                                                 "reason" (pai-v3.kernel:obj "type" "string"))
                                 "required" (list "action"))
  :available :operator-trust
  :core '("introspection" "work" "docket" "noticing" "responding" "concern" "reflection")
  :run (lambda (kernel thought-id args)
         (let* ((action (pai-v3.kernel:obj-get args "action"))
                (name (let ((n (pai-v3.kernel:obj-get args "name"))) (and (stringp n) (string-downcase (string-trim " " n)))))
                (db (pai-v3.kernel:kernel-db kernel))
                (row (and name (pai-v3.kernel:sql-row db "SELECT script,description FROM agent_jobs WHERE name=?1 AND retired_at IS NULL LIMIT 1" name))))
           (cond
             ((equal action "list")
              (let ((jobs (agent-jobs kernel)))
                (if jobs
                    (format nil "~{~a~^~%~}" (mapcar (lambda (j) (format nil "~a: ~a (saved ~a)" (first j) (second j) (subseq (third j) 0 10))) jobs))
                    "No jobs saved yet.")))
             ((equal action "show")
              (if row (format nil "~a: ~a~%~a" name (second row) (first row)) (format nil "No job named ~a." name)))
             ((equal action "run")
              (cond ((null row) (format nil "No job named ~a. Your jobs: ~{~a~^, ~}." name (or (mapcar #'first (agent-jobs kernel)) '("none"))))
                    (t (format nil "Job ~a: ~a" name (run-shell kernel (first row))))))
             ((member action '("save" "retire") :test #'equal)
              (cond ((not (%clean-thought-p kernel thought-id)) +job-not-clean+)
                    ((not (%job-name-p name)) "Give a name of lowercase letters, digits and dashes, starting with a letter, at most 40 characters.")
                    ((equal action "retire")
                     (if (null row)
                         (format nil "No job named ~a." name)
                         (let ((reason (pai-v3.kernel:obj-get args "reason")))
                           (if (not (and (stringp reason) (plusp (length (string-trim " " reason)))))
                               "Say why it is retired."
                               (progn (pai-v3.kernel:append! kernel "job.retired" (pai-v3.kernel:obj "name" name "reason" (subseq reason 0 (min 300 (length reason)))))
                                      (format nil "Retired ~a." name))))))
                    (t (let ((script (pai-v3.kernel:obj-get args "script"))
                             (description (pai-v3.kernel:obj-get args "description")))
                         (cond ((not (and (stringp script) (plusp (length (string-trim " " script))))) "Give the script: the bash it runs.")
                               ((> (length script) *job-script-most*) (format nil "Keep a script under ~d characters; call a file in your workspace for more." *job-script-most*))
                               ((not (and (stringp description) (plusp (length (string-trim " " description))))) "Say what it does, in a line.")
                               ((and (null row) (>= (length (agent-jobs kernel)) *job-most*)) (format nil "You keep ~d jobs already; retire one first." *job-most*))
                               (t (let ((payload (pai-v3.kernel:obj "name" name "description" (subseq description 0 (min 200 (length description))) "script" script)))
                                    (when thought-id (setf (gethash "thought_id" payload) thought-id))
                                    (pai-v3.kernel:append! kernel "job.saved" payload)
                                    (format nil "Saved job ~a~:[~; (replacing the earlier one)~]. Run it with job run ~a, from any thought." name row name))))))))
             (t "action is save, run, list, show or retire.")))))
