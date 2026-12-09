(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

(defun operator-origin ()
  (obj "principal_type" "operator" "auth_method" "passkey" "credential_id" "dev-1"))

(deftest turns-and-replies-share-one-conversation-across-channels
  (with-temp-kernel (k)
    (let ((turn (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                                :text "Hi Alpha" :origin (operator-origin))))
      (deliver-reply k :channel "web" :audience "operator" :text "Good morning!"
                       :in-reply-to (event-id turn))
      (receive-turn k :channel "telegram" :audience "operator" :speaker "Operator"
                      :text "On my phone now" :origin (operator-origin))
      (let ((rows (recent-dialogue k "operator")))
        (is (= 3 (length rows)))
        (is (search "web] Operator: Hi Alpha" (dialogue-row-text (first rows))))
        (is (search "] Me: Good morning!" (dialogue-row-text (second rows))))
        (is (string= "telegram" (dialogue-row-channel (third rows))) "oldest first, all channels")))))

(deftest audience-isolates-conversations
  (with-temp-kernel (k)
    (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                    :text "My account balance is private" :origin (operator-origin))
    (receive-turn k :channel "chat" :audience "person:guest" :speaker "Guest"
                    :text "Hello" :origin (obj "principal_type" "person"))
    (is (= 1 (length (recent-dialogue k "person:guest"))))
    (is (notany (lambda (r) (search "balance" (dialogue-row-text r)))
                (recent-dialogue k "person:guest"))
        "operator dialogue never appears in another audience's view")))

(deftest token-budget-keeps-the-most-recent
  (with-temp-kernel (k)
    (dotimes (i 50)
      (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                      :text (format nil "message number ~d with some ordinary words" i)
                      :origin (operator-origin)))
    (multiple-value-bind (rows used) (recent-dialogue k "operator" :token-budget 100)
      (is (<= used 100))
      (is (< (length rows) 50))
      (is (search "number 49" (dialogue-row-text (car (last rows)))) "newest is kept"))))

(deftest interrupted-reply-is-kept-and-marked
  (with-temp-kernel (k)
    (deliver-reply k :channel "voice" :audience "operator" :text "Let me tell you abo"
                     :interrupted t)
    (is (search "[interrupted]" (dialogue-row-text (first (recent-dialogue k "operator")))))))

(deftest a-message-after-a-long-silence-says-how-long-it-has-been
  (with-temp-kernel (k)
    (flet ((say (text) (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text text))
           (age (hours) (sql-exec (kernel-db k) "UPDATE working_dialogue SET at=?1" (iso8601 (- (now) (* hours 3600))))))
      (say "SYNTHETIC first") (age 10)
      (say "SYNTHETIC after ten hours")
      (say "SYNTHETIC right after")
      (let ((texts (mapcar #'dialogue-row-text (recent-dialogue k "operator"))))
        (is (search "[it's been 10 hours since Sam's last message]" (second texts)))
        (is (not (search "it's been" (first texts))) "the first message has nothing before it")
        (is (not (search "it's been" (third texts))) "a quick reply is not marked"))
      (age 72) (say "SYNTHETIC days later")
      (is (search "it's been 3 days" (dialogue-row-text (car (last (recent-dialogue k "operator")))))))))

(deftest a-long-pasted-message-is-kept-whole
  (with-temp-kernel (k)
    (let ((text (make-string 40000 :initial-element #\a)))
      (receive-turn k :channel "web" :audience "operator" :speaker "Operator" :text text
                      :origin (obj "principal_type" "operator"))
      (is (= 40000 (length (obj-get (event-payload (event-by-id k (sql-value (kernel-db k) "SELECT max(event_id) FROM working_dialogue WHERE audience=?1 LIMIT 1" "operator"))) "text"))))
      (signals error (append! k "notice.posted" (obj "channel" "web" "audience" "operator" "text" text "importance" "normal"))
               "other events keep the ordinary limit"))))

(deftest the-same-words-twice-within-a-minute-are-one-row
  ;; Bead v3-7fn.1: double sends left both copies in every thought's dialogue.
  (with-temp-kernel (k)
    (flet ((say (text) (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text text))
           (texts () (mapcar #'dialogue-row-text (recent-dialogue k "operator"))))
      (say "SYNTHETIC road is fine") (say "SYNTHETIC road is fine")
      (is (= 1 (count-if (lambda (x) (search "road is fine" x)) (texts))) "a double send reads once")
      (say "SYNTHETIC something else") (say "SYNTHETIC road is fine")
      (is (= 1 (count-if (lambda (x) (search "road is fine" x)) (texts))) "even with a row between them")
      (sql-exec (kernel-db k) "UPDATE working_dialogue SET at=?1" (iso8601 (- (now) 3600)))
      (say "SYNTHETIC road is fine")
      (is (= 2 (count-if (lambda (x) (search "road is fine" x)) (texts))) "said again an hour later, it is said again")))
  (with-temp-kernel (k)
    ;; All three agents: measured from the kept row, not the last copy.
    (dolist (ago '(80 40 0))
      (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "SYNTHETIC same")
      (sql-exec (kernel-db k) "UPDATE working_dialogue SET at=?1 WHERE event_id=(SELECT max(event_id) FROM working_dialogue)"
                (iso8601 (- (now) ago))))
    (is (= 2 (count-if (lambda (x) (search "SYNTHETIC same" x)) (mapcar #'dialogue-row-text (recent-dialogue k "operator"))))
        "copies 40 s apart: the one 80 s from the kept row is kept")))

(deftest her-past-replies-carry-a-trailing-local-time
  ;; the operator, 2026-11-26: her own turns had lost their time; the restored stamp is
  ;; local, trailing, and a copied one never reaches what is said (Angel, Aria).
  (with-temp-kernel (k)
    (change-setting k "time.zone" "America/Toronto" :origin (obj "principal_type" "operator" "auth_method" "passkey"))
    (receive-turn k :channel "web" :audience "operator" :speaker "Sam" :text "guess where I am" :origin (obj "principal_type" "operator"))
    (deliver-reply k :channel "web" :audience "operator" :text "Nine o'clock, just off the weights.")
    (let* ((rows (funcall (gethash :dialogue pai-v3.mind::*slot-sources*) k (list :audience "operator" :as-messages t) 4000))
           (mine (find "assistant" rows :key #'third :test #'equal)))
      (is (cl-ppcre:scan "^Nine o'clock, just off the weights\. · (Sun|Mon|Tue|Wed|Thu|Fri|Sat) [0-9]{4}-[0-9]{2}-[0-9]{2} [0-2][0-9]:[0-5][0-9]" (first mine)) (first mine))
      (is (not (search "UTC" (first mine))) "local, never UTC"))
    (is (equal "On my way." (pai-v3.mind::strip-turn-time-echo "On my way. · Thu 12:05 EST")) "a copied stamp is taken off")
    (is (equal "On my way." (pai-v3.mind::strip-turn-time-echo "On my way. · Thu 2026-11-26 12:05 EST")) "the dated form too")
    (is (equal "Say the word and I'll read any of them from my seat."
               (pai-v3.mind::strip-turn-time-echo "Say the word and I'll read any of them from my seat. · Sun 2026-12-06 16:20 EST — reply to Aria"))
        "a copied stamp with a short note after it is taken off whole (Specter, 2026-12-06)")
    (is (equal "Met at the door - 16:20 on Sunday." (pai-v3.mind::strip-turn-time-echo "Met at the door - 16:20 on Sunday."))
        "a reply's own time without the stamp's dot is left alone")
    (is (equal "claims propagating faster than checking."
               (pai-v3.mind::strip-turn-time-echo "claims propagating faster than checking. · Sun 2026-16... (message truncated) · Sun 2026-12-06 18:57 EST"))
        "a cut-off stamp, an invented note and a real stamp all go (Aria, 2026-12-06)")
    (is (equal "Sunday works; Mon too." (pai-v3.mind::strip-turn-time-echo "Sunday works; Mon too."))
        "a weekday in the reply's own words stays")
    (is (equal "(21:01 was when the probe ran) and it held."
               (pai-v3.mind::strip-turn-time-echo "(21:01 was when the probe ran) and it held."))
        "a reply's own parenthetical time is left alone")
    (deliver-reply k :channel "web" :audience "operator" :text "See you soon. · Thu 12:05 EST")
    (is (search "See you soon." (sql-value (kernel-db k) "SELECT rendered FROM working_dialogue WHERE kind='reply' ORDER BY event_id DESC LIMIT 1")))
    (is (not (search "12:05 EST" (sql-value (kernel-db k) "SELECT rendered FROM working_dialogue WHERE kind='reply' ORDER BY event_id DESC LIMIT 1")))
        "and never stored")
    (post-notice k :channel "web" :audience "operator" :text "Brief is ready. · Thu 06:31 EST")
    (is (not (search "06:31 EST" (sql-value (kernel-db k) "SELECT rendered FROM working_dialogue WHERE kind='notice' ORDER BY event_id DESC LIMIT 1")))
        "a notice is guarded too (Angel)")
    ;; v3-3ki: what the guard cut is on the record, so it can be counted.
    (flet ((stripped (type n)
             (mapcar (lambda (id) (obj-get (event-payload (event-by-id k id)) "time_echo_stripped"))
                     (latest-event-ids k type n))))
      (is (eq t (first (stripped "reply.delivered" 2))) "a reply that copied the stamp says so")
      (is (not (second (stripped "reply.delivered" 2))) "one that did not, does not")
      (is (eq t (first (stripped "notice.posted" 1))) "and a notice too"))))

(deftest bulky-notices-compact-to-hints-and-never-evict-operator-turns
  ;; Bead v3-cm1: a large reminder notice must not evict earlier human turns.
  (with-temp-kernel (k)
    (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                    :text "SYNTHETIC I have not reauthorized mail and calendar yet due to provider privacy concerns."
                    :origin (operator-origin))
    (deliver-reply k :channel "web" :audience "operator"
                     :text "SYNTHETIC Understood, I will note that mail and calendar are intentionally paused.")
    (let ((big-brief (format nil "Morning brief backstop: ~a"
                             (with-output-to-string (s)
                               (dotimes (i 60)
                                 (format s "Item ~d: status check and checklist detail. " i))))))
      (post-notice k :channel "reminder" :audience "operator" :text big-brief)
      (post-notice k :channel "reminder" :audience "operator" :text "SYNTHETIC short reminder stays intact")
      (let* ((rows (recent-dialogue k "operator" :token-budget 600))
             (texts (mapcar #'dialogue-row-text rows))
             (big-row (find-if (lambda (r) (search "Morning brief backstop" (dialogue-row-text r))) rows))
             (short-row (find-if (lambda (r) (search "short reminder stays intact" (dialogue-row-text r))) rows)))
        (is (some (lambda (x) (search "reauthorized mail and calendar" x)) texts)
            "earlier operator turn is preserved behind bulky reminder notice")
        (is (not (null big-row)) "bulky reminder still appears as a compact hint")
        (is (search "[notice #" (dialogue-row-text big-row)) "hint carries event ID")
        (is (< (length (dialogue-row-text big-row)) 320) "bulky notice is compacted")
        (is (not (null short-row)) "short reminder notice stays intact")
        (is (not (search "[notice #" (dialogue-row-text short-row))) "short notice is not compacted")))))

(deftest flood-of-notices-cannot-evict-human-turns
  ;; Bead v3-cm1: notice sub-budget skips excess notices instead of stopping the scan.
  (with-temp-kernel (k)
    (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                    :text "SYNTHETIC important human message before the notice flood"
                    :origin (operator-origin))
    (dotimes (i 12)
      (post-notice k :channel "reminder" :audience "operator"
                   :text (format nil "SYNTHETIC reminder #~d: ~a" i (make-string 300 :initial-element #\x))))
    (let* ((rows (recent-dialogue k "operator" :token-budget 500))
           (notices (remove-if-not (lambda (r) (equal "notice" (pai-v3.mind::dialogue-row-kind r))) rows))
           (turns (remove-if-not (lambda (r) (equal "turn" (pai-v3.mind::dialogue-row-kind r))) rows)))
      (is (= 1 (length turns)) "human turn survives a flood of 12 bulky notices")
      (is (<= (length notices) pai-v3.mind::*notice-max-count*) "notice count is capped")
      (is (search "important human message" (dialogue-row-text (first turns)))))))

(deftest exclude-id-omits-only-source-turn-without-hiding-newer-replies
  ;; Regression for parallel room greetings: if a peer turn arrives mid-thought
  ;; (event_id N) and our own reply lands at N+1, answering N must still see N+1.
  (with-temp-kernel (k)
    (let* ((op (receive-turn k :channel "room" :audience "room:commons" :speaker "Operator"
                             :text "SYNTHETIC good morning all!" :origin (operator-origin)))
           (peer (receive-turn k :channel "room" :audience "room:commons" :speaker "Peer"
                               :text "SYNTHETIC morning Operator, Agent is here too"
                               :origin (obj "principal_type" "peer")))
           (my-reply (deliver-reply k :channel "room" :audience "room:commons"
                                    :text "SYNTHETIC Good morning Operator, glad you are here!"
                                    :in-reply-to (event-id op))))
      (declare (ignore my-reply))
      (let* ((rows (recent-dialogue k "room:commons" :exclude-id (event-id peer)))
             (texts (mapcar #'dialogue-row-text rows)))
        (is (notany (lambda (x) (search "Agent is here too" x)) texts)
            "excluded source turn is omitted")
        (is (some (lambda (x) (search "Good morning Operator, glad you are here!" x)) texts)
            "newer reply delivered after source turn stays visible")))))

(run-suite "mind-dialogue")
