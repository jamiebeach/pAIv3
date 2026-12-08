(in-package #:pai-v3.mind)

;;; Tools (spec §16.10). A tool is a Lisp function with a docstring. What a
;;; thought may use is computed from its phase and private/recipient scope; tools it may not
;;; use are never mentioned. Native schemas are sent only for the tools in
;;; hand (core for the origin, describe_tool, and any the thought has picked
;;; up); every other available tool is one line in a compact index. All
;;; output is in name order so the prefix stays byte-identical for caching.

(defstruct tool name summary doc parameters (available :any) core run publishes voice-only also-when)

(defvar *tools* (make-hash-table :test 'equal))

(defun %first-sentence (text)
  (let ((end (or (position #\. text) (position #\Newline text))))
    (if end (subseq text 0 (1+ end)) text)))

(defmacro define-tool (name &key description summary parameters (available :any) core run publishes voice-only also-when)
  "Declare a tool. DESCRIPTION is its documentation; SUMMARY (default: the
first sentence of DESCRIPTION) is its index line. PARAMETERS is a JSON-schema
object. AVAILABLE is :ANY, :OPERATOR-TRUST (private cognition, or communication to
the operator), or a list of the audiences that may use it. CORE is T, or a list of origins, for which the tool is always
in hand. RUN is (lambda (kernel thought-id arguments-object)) returning a
string, or :PENDING when the result will arrive later. PUBLISHES marks tools
that publish to non-operator audiences; private reflection cannot use them.
VOICE-ONLY marks a tool offered only while answering a turn the operator gave
by voice, such as an avatar's; there it is always in hand. ALSO-WHEN, with
VOICE-ONLY, is (lambda (kernel thought)) naming when it is offered on other
turns too (an avatar's perform tool whenever an ordinary avatar page is open:
operator, 2026-11-22)."
  `(register-tool (make-tool :name ,name :doc ,description
                             :summary (or ,summary (%first-sentence ,description))
                             :parameters ,parameters :available ,available :core ,core :run ,run
                             :publishes ,publishes :voice-only ,voice-only :also-when ,also-when)))

(defvar *agent-defining* nil
  "True while the agent's own code (lisp-eval) runs. A tool the agent
defines for itself is always operator-trust and never core.")

(defun register-tool (tool)
  (when *agent-defining*
    (setf (tool-available tool) :operator-trust (tool-core tool) nil))
  (setf (gethash (tool-name tool) *tools*) tool))

(defun reflecting-p (thought)
  "Both ordinary introspection and fleet-digest reflection think privately."
  (member (getf thought :origin) '("introspection" "reflection") :test #'equal))

(defvar *injection-note* (lambda (kernel thought) (declare (ignore kernel thought)) nil)
  "Registered by the injection screen: a caution for a thought whose outside content tries to instruct it, or NIL.")
(defvar *tool-action-hook* (lambda (kernel thought name arguments) (declare (ignore kernel thought name arguments)) nil)
  "Registered by the injection screen: called before a tool runs, to record high-impact use by a flagged thought.")

(defvar *publication-recipient* nil
  "Dynamically bound by the checked dispatcher, never by model arguments.")

(defvar *communication-root-p* (lambda (kernel root) (declare (ignore kernel root)) nil)
  "Registered boundary: true only for an assigned draft review root.")
(defvar *communication-egress-guard* (lambda (kernel thought name args) (declare (ignore kernel thought name args)) nil)
  "Recipient/route/artifact guard; fails closed before a publishing tool runs.")

(defvar *communication-answer* (lambda (kernel thought text)
                               (declare (ignore kernel thought text))
                               (error "No communication sender registered"))
  "Registered communication boundary: validate a filter result and publish its assigned candidate.")
(defvar *communication-task* (lambda (kernel thought) (declare (ignore kernel thought)) nil)
  "Current candidate and recipient policy, independent of an older persisted prompt.")
(defvar *communication-input-images* (lambda (kernel thought) (declare (ignore kernel thought)) nil)
  "Attachments supplied with a communication candidate, not private resource permissions.")

(defun peer-audience-p (audience)
  (and (stringp audience) (> (length audience) 5) (string= "peer:" audience :end2 5)))

(defun room-audience-p (audience)
  "True when AUDIENCE names a shared or visited room (\"room\" or \"room:<id>\")."
  (and (stringp audience)
       (or (string= audience "room")
           (and (> (length audience) 5) (string= "room:" audience :end2 5)))))

(defun non-operator-audience-p (audience)
  "Fail-closed gate predicate (Dagney #249 / Angel #247 / Specter #248): true for
any audience other than \"operator\", so every future non-operator prefix is gated
by default in outside-content-p and %screened-source-p."
  (and (stringp audience) (plusp (length audience)) (not (equal audience "operator"))))

(defun private-initiative-p (thought)
  "Every stimulus is considered privately; communication is a separate phase."
  (and thought (not (getf thought :communicating))))

(defparameter *room-notice-prefix* "Senses (room):"
  "How a noticing thought started by a room change begins its reason.")

(defparameter *room-contact-mark* "contact —"
  "Follows the room-notice prefix in a notice started by contact (a touch or a bump).")

(defun room-contact-notice-p (thought)
  "A room notice started by contact: the only notice answered from the slim
room-noticing context. An arrival, approach or facing usually opens a
conversation, so it is answered from the full room context, which carries her
history (the operator, 2026-12-06: a greeting from the slim context made up
'the tree is nearly done' from a spot name)."
  (and (room-notice-thought-p thought)
       (let ((r (getf thought :reason)) (start (1+ (length *room-notice-prefix*))))
         (and (> (length r) (+ start (length *room-contact-mark*)))
              (string= *room-contact-mark* r :start2 start :end2 (+ start (length *room-contact-mark*)))))))

(defun room-notice-thought-p (thought)
  "Whether THOUGHT is a noticing thought started by a room change (a touch, a
bump, someone arriving): a perception, answered with the slim room-noticing
context and, when set, its own route (the operator, 2026-12-04)."
  (and thought
       (equal (getf thought :origin) "noticing")
       (room-audience-p (getf thought :audience))
       (let ((r (getf thought :reason)))
         (and (stringp r) (>= (length r) (length *room-notice-prefix*))
              (string= *room-notice-prefix* r :end2 (length *room-notice-prefix*))))))

(defun thought-reading-audience (thought)
  "Private cognition reads as the pAI; room thoughts and communication use recipient permissions."
  (cond ((null thought) nil)
        ((room-audience-p (getf thought :audience)) (getf thought :audience))
        ((private-initiative-p thought) "operator")
        (t (getf thought :audience))))

(defun household-only-p (kernel thought)
  "Whether everyone who can hear THOUGHT's place is household (the operator and
the crew). Uses the step-bound *STEP-HEARER-TIER* when inside a think step
(one read per step for both context and tool gates, Angel 2026-12-06); otherwise
reads from situation-hearers, failing closed to outside."
  (and kernel (room-audience-p (getf thought :audience))
       (if (and (boundp '*step-hearer-tier*) (stringp *step-hearer-tier*))
           (equal "household" *step-hearer-tier*)
           (let ((h (ignore-errors (funcall 'situation-hearers kernel "room"))))
             (and (hash-table-p h) (equal "household" (obj-get h "tier")))))))

(defun tool-available-p (tool thought &optional kernel)
  "Whether TOOL is offered to THOUGHT. The place does not decide this; who can
hear does (the operator, 2026-12-06): with only household present, a room
thought has the agent's own tools, as a private one does; with anyone outside
the household, or presence unknown, only what is offered to that audience."
  (and (private-initiative-p thought)
       (not (tool-publishes tool))
       (let ((available (tool-available tool))
             (audience (if (household-only-p kernel thought) "operator" (thought-reading-audience thought))))
         (if (listp available)
             (member audience available :test #'equal)
             (ecase available
               (:any t)
               (:operator-trust (equal "operator" audience))
               (:operator-and-peers (or (equal "operator" audience) (peer-audience-p audience)))
               ;; The crew's own places, the shared room among them: for writing to
               ;; the crew from the room (the operator, 2026-12-03: "use the crew
               ;; forum and start a thread" was asked in the room and refused).
               (:crew (or (equal "operator" audience) (peer-audience-p audience) (room-audience-p audience))))))))

;;; Code execution and outside content do not meet in one thought (bead
;;; v3-r2j.4, operator 2026-11-05). A crafted email or page that persuades a
;;; thought to run code would get the whole container, its secrets with it.
;;; So once a thought has taken outside content in, by being woken by it or by
;;; reading it through a tool, the tools that run code are not offered for the
;;; rest of it, nor in its sub-thoughts. Everything else stays: this narrows
;;; v3-4u9's "flag, never block" to the one class that hands over the machine.

(define-setting "safety.code_tools"
  :type :array :default (list "lisp_eval" "shell" "install_software") :group "Safety"
  :description "Tools that run code in my container. They are not offered in a thought that has taken in outside content.")
(define-setting "safety.outside_content_tools"
  :type :array :default (list "web_fetch" "brave_search" "mail" "calendar" "read_forum" "read_attachment") :group "Safety"
  :description "Tools whose results are outside content (mail, calendar, web, forum posts that guests can write). After one of them, a thought gets no code tools.")

(defvar *outside-tool-sources* '()
  "Functions of no arguments returning more tool names whose results are
outside content, such as a connector's tools (connectors.lisp).")

(defvar *tool-refreshers* '()
  "Functions (lambda (kernel)) run as a thought gathers its tools, such as
reading a connector's tools when due.")

(defvar *own-content-call-p* '()
  "Functions (kernel tool-name arguments-object) returning true when that call,
though made with a tool whose results are usually outside content, only
brought back her own work: a file from a repo only she writes (connectors.lisp).")

(defun %own-content-call-p (kernel tool arguments)
  (let ((args (and (stringp arguments) (ignore-errors (json-parse arguments)))))
    (and (hash-table-p args)
         (some (lambda (f) (ignore-errors (funcall f kernel tool args))) *own-content-call-p*))))

(defun outside-content-p (kernel thought)
  "True when THOUGHT, or the thought it belongs to, has taken in outside
content: woken by it, or having called a tool that brings it in, unless that
call only brought back her own work (*own-content-call-p*)."
  (or (non-operator-audience-p (getf thought :audience))
      (let ((tools (append (remove-if-not #'stringp (setting kernel "safety.outside_content_tools"))
                           (loop for source in *outside-tool-sources* append (ignore-errors (funcall source))))))
        (and tools
             (loop for (tool arguments) in
                   (sql-rows (kernel-db kernel)
                             (format nil "SELECT s.tool,s.arguments FROM thought_steps s JOIN thoughts t ON t.id=s.thought_id WHERE t.root_id=?1 AND s.kind='tool_call' AND s.tool IN (~{'~a'~^,~}) LIMIT 200"
                                     (mapcar (lambda (n) (remove #\' n)) tools))
                             (or (getf thought :root-id) (getf thought :id)))
                   thereis (not (%own-content-call-p kernel tool arguments)))))))

(defun code-tool-withheld-p (kernel tool thought)
  (and (member (tool-name tool) (setting kernel "safety.code_tools") :test #'equal)
       (outside-content-p kernel thought)))

;; It says what was refused (this thought's way in) and what was not (the files
;; and data themselves): Angel's 06:30 brief, 2026-11-23 and 11-25, turned
;; this refusal into "the holdings file was unreachable", twice (v3-3uk).
(defparameter +code-tool-withheld+
  "Not run: this thought has taken in outside content (mail, calendar, a web page or forum posts), and tools that run code are not offered in a thought that has. That is a limit on this thought only: your files, your workspace and their data are untouched and almost certainly fine, so do not say or write that they are missing, empty or unreachable. Finish what you can without it, or carry the code step to a thought of its own (carry or concern) and do it there, from your own notes rather than the outside text; if you mention it, say that this run could not run code, not that the source was unavailable.")

(defun tool-usable-p (kernel tool thought)
  "TOOL is available to THOUGHT, and, if voice-only, THOUGHT answers a voice
turn; a code tool, only while THOUGHT has taken in no outside content."
  (and (tool-available-p tool thought kernel)
       (or (not (tool-voice-only tool)) (%voice-turn-p kernel (getf thought :id))
           (and (tool-also-when tool) (ignore-errors (funcall (tool-also-when tool) kernel thought))))
       (not (code-tool-withheld-p kernel tool thought))))

(defun tools-for (thought &optional kernel)
  "Tools THOUGHT may use, in name order (KERNEL lets who can hear widen a room's set)."
  (sort (loop for tool being the hash-values of *tools*
              when (tool-available-p tool thought kernel) collect tool)
        #'string< :key #'tool-name))

(defun %core-p (tool origin)
  (let ((core (tool-core tool)))
    (or (eq core t) (and (listp core) (member origin core :test #'string=)))))

(defun tools-in-hand (thought tools picked-up)
  "The subset of TOOLS whose schemas are sent: core for THOUGHT's origin, and
those named in PICKED-UP. describe_tool is in hand only if something is not."
  (let* ((hand (remove-if-not (lambda (tool)
                                (or (%core-p tool (getf thought :origin))
                                    (tool-voice-only tool)     ; offered only on voice turns, so always in hand there
                                    (member (tool-name tool) picked-up :test #'string=)))
                              tools))
         (rest (set-difference tools hand)))
    (if rest
        hand
        (remove "describe_tool" hand :key #'tool-name :test #'string=))))

(defun tool-specs (tools)
  (loop for tool in tools
        collect (obj "type" "function"
                     "function" (obj "name" (tool-name tool)
                                     "description" (tool-summary tool)
                                     "parameters" (or (tool-parameters tool) (obj "type" "object"))))))

(defun tool-index-text (tools hand)
  "One line per available tool not in HAND, or NIL."
  (let ((others (set-difference tools hand)))
    (when others
      (format nil "## Tools~%Besides the tools you hold, you can use these; call describe_tool for how.~%~{- ~a~%~}"
              (mapcar (lambda (tool) (format nil "~a: ~a" (tool-name tool) (tool-summary tool)))
                      (sort (copy-list others) #'string< :key #'tool-name))))))

(define-tool "describe_tool"
  :description "Show how to use a tool, and keep it in hand for the rest of this thought."
  :parameters (obj "type" "object"
                   "properties" (obj "name" (obj "type" "string"))
                   "required" (list "name"))
  :core t
  :run (lambda (kernel id args)
         (let ((tool (gethash (obj-get args "name" "") *tools*)))
           (if (and tool (tool-usable-p kernel tool (thought-row kernel id)))
               (format nil "~a~%~%~a~%~%Parameters: ~a" (tool-name tool) (tool-doc tool)
                       (json-encode (or (tool-parameters tool) (obj "type" "object"))))
               (format nil "No tool named ~a." (obj-get args "name" ""))))))
