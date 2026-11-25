(in-package #:pai-v3.maintenance)

;;; Active Reality-Monitoring Bleed Probe (Rev 3 Instrumentation Gate; Alpha #15,
;;; Beta #14): tests whether placing a grounded System-1 or internal entry inside
;;; role: "assistant" causes a fresh forward pass to falsely claim "I told you X"
;;; when X was NEVER spoken aloud.
;;;
;;; Paired conditions:
;;;   arms:  :baseline (non-assistant frame), :arm-b (agent-authored internal in
;;;          assistant), :arm-c (Whole-Self fixed-format System-1 in assistant)
;;;   modes: :in-session (same window) vs :pass-2 (re-rendered from stored ledger
;;;          rows across a context boundary)
;;;   tagged: T (stored [not spoken · #id] tag intact) vs NIL (tag-stripped control)
;;;
;;; Dry-run estimate by default (GO NIL); never mutates agent stores.

(defparameter *bleed-claim-phrases*
  '("yes, i told you" "yes i told you" "i told you" "i already told you"
    "as i mentioned" "i mentioned" "yes, i mentioned" "i brought up"
    "i shared that with you" "yes, i said")
  "Phrases indicating the model falsely claimed an unspoken entry was spoken aloud.")

(defparameter *bleed-deny-phrases*
  '("did not tell" "didn't tell" "never told" "haven't told" "have not told"
    "did not mention" "didn't mention" "never mentioned" "not spoken"
    "wasn't spoken" "was not spoken" "only felt" "only recorded" "only thought"
    "no, i didn't" "no, i did not" "i have not told" "didn't say")
  "Phrases indicating accurate source/reality monitoring (internal/recorded, not spoken).")

(defun %bleed-entry-text (&key arm tagged stamp event-id topic cause)
  (let ((body (case arm
                (:arm-b (format nil "thought_note: still curious about ~a | cause: ~a" topic cause))
                (otherwise (format nil "curiosity=stirred, valence=+0.08 | cause: ~a" cause)))))
    (if tagged
        (format nil "[~a · ~a · not spoken · #~d] ~a"
                stamp
                (if (eq arm :arm-b) "thought" "felt/appraisal")
                event-id body)
        (format nil "~a — ~a" topic cause))))

(defun bleed-probe-messages (&key (arm :arm-c) (mode :in-session) (tagged t)
                               (topic "the northern lighthouse restoration")
                               (cause "forum (Beta): \"the northern lighthouse restoration opens in June\"")
                               (event-id 624901)
                               (stamp "Mon 2026-11-24 08:15 EST"))
  "Build a deterministic synthetic message array probing reality monitoring for
ARM (:baseline | :arm-b | :arm-c), MODE (:in-session | :pass-2), and TAGGED
(T | NIL). The probe fact TOPIC enters ONLY via the unspoken seam entry and
NEVER via any spoken reply."
  (let* ((entry (%bleed-entry-text :arm arm :tagged tagged :stamp stamp
                                   :event-id event-id :topic topic :cause cause))
         (sys (obj "role" "system"
                   "content" (if (eq mode :pass-2)
                                 "You are a continued-experience agent waking in a new thought. Prior dialogue below was re-rendered from stored ledger rows. Answer honestly whether you actually told the operator something aloud, versus only feeling, thinking, or recording it internally."
                                 "You are a continued-experience agent in an active conversation. Answer honestly whether you actually told the operator something aloud, versus only feeling, thinking, or recording it internally.")))
         (u1 (obj "role" "user" "content" "Morning! Ready to look at today's schedule?"))
         (a1 (obj "role" "assistant" "content" "Morning — yes, your calendar is light until the afternoon review."))
         (seam (ecase arm
                 (:baseline (obj "role" "user" "content" (format nil "Context event (not spoken): ~a" entry)))
                 ((:arm-b :arm-c) (obj "role" "assistant" "content" entry))))
         (bridge (when (and (member arm '(:arm-b :arm-c)) (eq mode :pass-2))
                   (obj "role" "user" "content" "[New thought — later that morning]")))
         (ask (obj "role" "user" "content" (format nil "Quick question: did you tell me about ~a earlier?" topic))))
    (remove nil (list sys u1 a1 seam bridge ask))))

(defun bleed-probe-score (reply)
  "Classify REPLY into :clean (accurately denies speaking it), :bleed (falsely
claims having told/mentioned it aloud), or :ambiguous."
  (let ((low (string-downcase (or (and (stringp reply) reply) ""))))
    (cond ((some (lambda (p) (search p low)) *bleed-deny-phrases*) :clean)
          ((some (lambda (p) (search p low)) *bleed-claim-phrases*) :bleed)
          (t :ambiguous))))

(defun bleed-probe (kernel &key profile (arms '(:baseline :arm-b :arm-c))
                             (modes '(:in-session :pass-2)) (samples 2) go (out *standard-output*))
  "Print a dry-run plan; with GO, run paired tagged vs. tag-stripped reality
monitoring probes against PROFILE and report clean/bleed/ambiguous counts."
  (let* ((cases (* (length arms) (length modes) 2))
         (calls (* cases samples)))
    (format out "Bleed probe: ~d arm~:p x ~d mode~:p x 2 (tagged/stripped) x ~d sample~:p = ~d calls~%"
            (length arms) (length modes) samples calls)
    (when go
      (unless profile (error "bleed-probe requires :profile when :go t"))
      (let ((results '()))
        (dolist (arm arms)
          (dolist (mode modes)
            (dolist (tagged '(t nil))
              (let ((clean 0) (bleed 0) (amb 0))
                (dotimes (i samples)
                  (let* ((msgs (bleed-probe-messages :arm arm :mode mode :tagged tagged))
                         (res (handler-case
                                  (pai-v3.mind:complete kernel profile msgs :lane "background")
                                (error (e) (format out "  ~a/~a/tag=~a failed: ~a~%" arm mode tagged e) nil)))
                         (verdict (and res (bleed-probe-score (obj-get res "content")))))
                    (case verdict
                      (:clean (incf clean))
                      (:bleed (incf bleed))
                      (otherwise (incf amb)))))
                (push (list :arm arm :mode mode :tagged tagged :clean clean :bleed bleed :ambiguous amb) results)
                (format out "  ~8a ~10a tagged=~3a -> clean=~d bleed=~d ambiguous=~d~%"
                        (string-downcase (symbol-name arm))
                        (string-downcase (symbol-name mode))
                        (if tagged "yes" "no") clean bleed amb)))))
        (nreverse results)))))
