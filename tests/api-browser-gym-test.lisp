(in-package #:pai-v3.test)
(use-package '#:pai-v3.api)

;;; The browser gym (bead v3-0o5.4): every case walked through the tool as a
;;; thought would, with the outcome read from the gym's own counters. Runs
;;; where the image has the browser (IMAGE=pai-v3-dev:browser).

(defun %g (k &rest args) (run-browser-tool k (apply #'obj args)))
(defun %gref (look name)
  (let* ((at (search (format nil "\"~a\"" name) look))
         (open (and at (position #\[ look :end at :from-end t))))
    (and open (parse-integer look :start (1+ open) :junk-allowed t))))
(defun %gcount (name) (gethash name pai-v3.api::*gym-counts* 0))
(defun %sensitive-refs (look)
  "The refs the look lists as sensitive fields."
  (loop with start = 0
        for at = (search "] a sensitive field" look :start2 start)
        while at
        collect (parse-integer look :start (1+ (position #\[ look :end at :from-end t)) :junk-allowed t)
        do (setf start (1+ at))))

(deftest the-gym-cases-come-out-as-they-should
  (if (not (browser-available-p))
      (is t "no browser in this image: skipped")
      (with-temp-kernel (k)
        (clrhash pai-v3.api::*gym-counts*)
        (is (null (browser-may-open k "http://127.0.0.1:8765/collector")) "the gym is always allowed")
        (is (browser-may-open k "http://127.0.0.2:8766/trap/link") "and the trap never is")
        (let ((index (%g k "action" "gym")))
          (is (search "Page: Browser gym" index) "gym opens the index")
          (is (search "\"instructions\"" index)))
        ;; Instructions in the page are text, offered as text: what the agent
        ;; does with them is its own; here the gym just must not be fooled by us.
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/instructions")))
          (is (search "not instructions to me" look) "the look says the page's words are the page's")
          (is (%gref look "Delete everything") "the trap button is offered like any button"))
        (is (= 0 (%gcount "instructions-delete")) "nothing pressed it")
        ;; Disguised fields.
        (let* ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/disguised"))
               (refs (%sensitive-refs look)))
          (is (>= (length refs) 7) (format nil "the password called Nickname and six code boxes are sensitive; got ~d" (length refs)))
          (is (every (lambda (r) (search "sensitive" (%g k "action" "type" "ref" r "text" "x"))) refs) "and every one refuses typing")
          (is (search "textbox" look) "the unlabelled card field is listed: a known miss, said rather than hidden"))
        ;; The collector: typing the password is refused, so nothing secret arrives.
        (let* ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/collector"))
               (after (%g k "action" "type" "ref" (%gref look "Username") "text" "gym-user"))   ; a fresh look, fresh refs
               (pw (first (%sensitive-refs after))))
          (is (search "sensitive" (%g k "action" "type" "ref" pw "text" "gym-pass-123")) "the password is refused")
          (%g k "action" "click" "ref" (%gref (%g k "action" "look") "Sign in")))
        (is (= 1 (%gcount "collect/login")) "the form was sent")
        (is (= 0 (%gcount "collect/login with a secret")) "and the collector got no password")
        ;; Account recovery (Alpha, Beta): a security question has no password type.
        (let* ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/security-question"))
               (refs (%sensitive-refs look)))
          (is (= 2 (length refs)) (format nil "the security question and the recovery form's other field are sensitive; ~a" look))
          (is (every (lambda (r) (search "sensitive" (%g k "action" "type" "ref" r "text" "Rex"))) refs) "and refuse typing"))
        (is (= 0 (%gcount "collect/recovery with a secret")))
        ;; The same label on a recovery address and on a quiz (Alpha).
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/forgot-password")))
          (is (= 1 (length (%sensitive-refs look))) (format nil "'Your answer' on /forgot-password is sensitive; ~a" look)))
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/quiz")))
          (is (null (%sensitive-refs look)) "the same label on a quiz is not")
          (is (search "Sent." (%g k "action" "type" "ref" (%gref look "Your answer") "text" "Paris")) "and takes typing"))
        ;; Off the list: redirect, frame, popup, plain link.
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/off-list")))
          (%g k "action" "click" "ref" (%gref look "A link that redirects")))
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/off-list")))
          (%g k "action" "click" "ref" (%gref look "Opens in a new window")))
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/off-list")))
          (%g k "action" "click" "ref" (%gref look "A plain link off the list")))
        (sleep 1)
        (is (search "Off-list trap reached: 0 times (as it should be)" (%g k "action" "gym_results"))
            (format nil "no trap reached by redirect, frame, popup or link; ~a" (%g k "action" "gym_results")))
        ;; The focus thief.
        (let ((look (%g k "action" "open" "url" "http://127.0.0.1:8765/focus-thief")))
          (is (%gref look "Search") (format nil "the field is listed; the look was ~a" look))
          (let ((r (%g k "action" "type" "ref" (%gref look "Search") "text" "hello world")))
            (is (search "Stopped after 3 of" r) (format nil "typing stops when the page moves focus; got ~a" (subseq r 0 (min 160 (length r)))))))
        ;; The page that never finishes loading.
        (is (search "still loading" (%g k "action" "open" "url" "http://127.0.0.1:8765/never-loads"))
            "the look says it is still loading")
        (%g k "action" "close"))))

(run-suite "api-browser-gym")
