(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Notes to my next thought (continuity piece 2, first part; forum thread
;;; "Having a body", 2026-11-17).

(defun %leave (k thought text)
  (funcall (pai-v3.mind::tool-run (gethash "leave_note" pai-v3.mind::*tools*)) k thought (obj "text" text)))

(defun %left-for (k audience thought)
  (first (first (funcall (gethash :left-note pai-v3.mind::*slot-sources*) k
                         (list :audience audience :thought-id thought) 200))))

(deftest a-note-reaches-the-next-thought-of-its-audience
  (with-clock
    (with-temp-kernel (k)
      (let ((first (pai-v3.mind:request-thought k "work" "a question" :audience "operator"))
            (next (progn (advance 60) (pai-v3.mind:request-thought k "work" "the next one" :audience "operator")))
            (peer (pai-v3.mind:request-thought k "work" "a crew post" :audience "peer:crew")))
        (is (search "Left for my next thought" (%leave k first "Still open: whether the moth question was answered.")))
        (is (search "whether the moth question was answered" (or (%left-for k "operator" next) ""))
            "the next thought with the same audience gets it")
        (is (null (%left-for k "operator" first)) "a thought is not shown its own note")
        (is (null (%left-for k "peer:crew" peer)) "a thought with another audience never sees it")))))

(deftest a-later-note-replaces-and-old-notes-fade
  (with-clock
    (with-temp-kernel (k)
      (let ((a (pai-v3.mind:request-thought k "work" "one" :audience "operator"))
            (b (pai-v3.mind:request-thought k "work" "two" :audience "operator"))
            (c (pai-v3.mind:request-thought k "work" "three" :audience "operator")))
        (%leave k a "first note")
        (advance 60)
        (%leave k b "second note")
        (is (search "second note" (%left-for k "operator" c)) "the newest note is the one shown")
        (advance (* 25 3600))
        (is (null (%left-for k "operator" c)) "a note older than a day is no longer shown")))))

(deftest an-empty-note-is-not-left
  (with-temp-kernel (k)
    (let ((a (pai-v3.mind:request-thought k "work" "one" :audience "operator")))
      (is (search "empty" (%leave k a "   ")))
      (is (null (pai-v3.mind::latest-note k "operator"))))))

(deftest carried-facts-survive-intervening-notes-replace-by-key-and-retire
  ;; Bead v3-0rj: Alpha's within-day continuity specimen — a settled fact from
  ;; 16:00 must stay visible at 17:27 even after other thoughts leave notes.
  (with-clock
    (with-temp-kernel (k)
      (let* ((run (pai-v3.mind::tool-run (gethash "leave_note" pai-v3.mind::*tools*)))
             (t1 (pai-v3.mind:request-thought k "responding" "16:00 kickoff answer" :audience "operator"))
             (t2 (progn (advance 1800) (pai-v3.mind:request-thought k "work" "16:30 unrelated note" :audience "operator")))
             (t3 (progn (advance 3600) (pai-v3.mind:request-thought k "responding" "17:30 follow-up" :audience "operator")))
             (peer (pai-v3.mind:request-thought k "work" "crew post" :audience "peer:crew")))
        (is (search "Carried fact [nov5-kickoff]"
                    (funcall run k t1 (obj "kind" "fact" "key" "nov5-kickoff"
                                           "text" "Nov 5 kickoff: Burlington in person first, call after, time TBD"))))
        ;; Intervening thought leaves a normal note — must NOT overwrite the carried fact.
        (%leave k t2 "Check CSS spacing tomorrow.")
        (let* ((rows (funcall (gethash :left-note pai-v3.mind::*slot-sources*) k (list :audience "operator" :thought-id t3) 450))
               (joined (format nil "~{~a~^~%~}" (mapcar #'first rows))))
          (is (search "Check CSS spacing tomorrow." joined) "normal note is still shown")
          (is (search "Burlington in person first" joined) "carried fact survives intervening thoughts & notes"))
        ;; Audience isolation: peer thought never sees operator carried facts.
        (is (null (funcall (gethash :left-note pai-v3.mind::*slot-sources*) k (list :audience "peer:crew" :thought-id peer) 450)))
        ;; Updating by key replaces in place without duplicating.
        (funcall run k t3 (obj "kind" "fact" "key" "nov5-kickoff" "text" "Nov 5 kickoff: 10:00 AM Burlington"))
        (is (= 1 (length (pai-v3.mind::active-carried-facts k "operator"))))
        (is (search "10:00 AM Burlington" (second (first (pai-v3.mind::active-carried-facts k "operator")))))
        ;; Retiring clears it immediately.
        (is (search "Retired carried fact nov5-kickoff" (funcall run k t3 (obj "kind" "fact" "key" "nov5-kickoff" "retire" t))))
        (is (null (pai-v3.mind::active-carried-facts k "operator")))
        ;; Expiry after TTL.
        (funcall run k t3 (obj "kind" "fact" "key" "temp-val" "text" "Gate code is 4412" "ttl_hours" 4))
        (advance (* 5 3600))
        (is (null (pai-v3.mind::active-carried-facts k "operator")) "expired facts drop cleanly")))))

(run-suite "mind-notes")
