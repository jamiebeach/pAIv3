(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.api)

;;; The restart receipt (beads v3-snn, v3-y1c): a boot checks the ledger's
;;; tail against its hashes, compares what it booted with to the last boot, and
;;; puts one receipt at the head of the first thought for the operator.

(defun %fp (&key (source "s1") (system "y1") (avatar "a1"))
  (obj "source" source "system" system "plugins" (obj "pai-avatar" "f088b0c") "avatar_model" avatar "wardrobe" "w1"))

(defun %task-of (k thought-id)
  (let ((messages (funcall pai-v3.mind::*assemble-thought-context* k (thought-row k thought-id) nil)))
    (obj-get (car (last messages)) "content")))

(deftest a-boot-says-what-changed-since-the-last
  (with-temp-kernel (k)
    (append! k "affect.moved" (obj "changes" (obj "arousal" 0.1) "cause" "test"))
    (let ((first (record-boot-receipt k :fingerprint (%fp))))
      (is (equal "first" (obj-get first "deploy_status")) "a first boot has nothing to compare with")
      (is (equal "verified" (obj-get first "integrity_status")) "an untouched record checks out")
      (is (plusp (obj-get first "checked_rows"))))
    (let ((same (record-boot-receipt k :fingerprint (%fp))))
      (is (equal "unchanged" (obj-get same "deploy_status")))
      (is (obj-get same "previous_boot_id") "each receipt names the one before"))
    (let ((changed (record-boot-receipt k :fingerprint (%fp :source "s2" :system "y2"))))
      (is (equal "updated" (obj-get changed "deploy_status")))
      (is (search "my source s1 -> s2" (format nil "~{~a~^; ~}" (coerce (obj-get changed "deploy_diff") 'list))) "what changed is named")
      (is (search "the container's system y1 -> y2" (format nil "~{~a~^; ~}" (coerce (obj-get changed "deploy_diff") 'list))))
      (is (search "Changed since my last boot: my source s1 -> s2" (receipt-line changed)))
      (is (search "not a memory of the gap" (receipt-line changed)) "and it says what it is not"))))

(deftest a-tampered-row-is-caught
  (with-temp-kernel (k)
    (append! k "affect.moved" (obj "changes" (obj "arousal" 0.1) "cause" "test"))
    (sql-exec (kernel-db k) "UPDATE pai_events SET event_json=replace(event_json,'test','edited') WHERE event_type='affect.moved'")
    (let ((r (record-boot-receipt k :fingerprint (%fp))))
      (is (equal "mismatch" (obj-get r "integrity_status")) "a row that no longer matches its hash is caught")
      (is (search "does NOT match its hash" (receipt-line r)) "and said plainly"))))

(deftest the-receipt-reaches-the-first-thought-for-the-operator-and-stays-for-it
  (with-temp-kernel (k)
    (record-boot-receipt k :fingerprint (%fp))
    (let ((private (request-thought k "private" "wondering" :audience "peer:beta"))
          (first (request-thought k "work" "a morning look" :audience "operator"))
          (second (request-thought k "work" "a later look" :audience "operator")))
      (is (not (search "Restart receipt" (%task-of k private))) "not to a thought for someone else")
      (let ((task (%task-of k first)))
        (is (eql 0 (search "Restart receipt" task)) "at the head of the first thought for the operator")
        (is (search "a morning look" task) "with the task itself after it"))
      (is (eql 0 (search "Restart receipt" (%task-of k first))) "and on every step of that thought, so its task never changes")
      (is (not (search "Restart receipt" (%task-of k second))) "never to a second thought")
      (is (search "Restart receipt" (funcall (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*)) k nil (obj "what" "continuity")))
          "and readable on demand"))))

(deftest a-restart-storm-loses-no-receipt
  ;; Alpha, Gamma, Beta (2026-11-21): two restarts before one thought for the
  ;; operator left the first receipt undelivered and unmentioned.
  (with-temp-kernel (k)
    (record-boot-receipt k :fingerprint (%fp))
    (let ((seen (request-thought k "work" "a look" :audience "operator")))
      (%task-of k seen))                                          ; the first receipt reaches a thought
    (let ((b1 (obj-get (record-boot-receipt k :fingerprint (%fp :source "s2")) "boot_id")))
      (let ((r (record-boot-receipt k :fingerprint (%fp :source "s3" :avatar "a2"))))
        (is (equal (list b1) (coerce (obj-get r "superseded") 'list)) "the undelivered boot is named")
        (let ((since (format nil "~{~a~^; ~}" (coerce (obj-get r "diff_since_delivered") 'list))))
          (is (search "my source s1 -> s3" since) "what changed since the operator last heard, across both boots")
          (is (search "my avatar model a1 -> a2" since)))
        (let ((task (%task-of k (request-thought k "work" "next look" :audience "operator"))))
          (is (search (format nil "This supersedes 1 earlier restart (~a)" b1) task) "the thought is told")
          (is (search "changed since the last receipt that did: my source s1 -> s3" task)))
        (is (search "superseded by a later restart before any thought"
                    (funcall (pai-v3.mind::tool-run (gethash "inspect" pai-v3.mind::*tools*)) k nil (obj "what" "continuity")))
            "and the record says what became of the superseded receipt")))))

(deftest arrival-note-frames-gap-changes-and-active-commitments-at-task-head
  ;; Bead v3-j2u.8: the coding agent's arrival note placed at task-head after an idle gap,
  ;; deterministic across steps of one thought, and yielding to a restart receipt.
  (with-clock
    (at-hour 10)
    (with-temp-kernel (k)
      (change-setting k "time.zone" "UTC" :origin (obj "principal_type" "operator"))
      (let ((t1 (request-thought k "work" "morning check" :audience "operator")))
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended' WHERE id=?1" t1))
      ;; Add an active commitment before the gap.
      (let ((due (+ (now) (* 4 3600))))
        (carry-add k :what "Send quarterly summary to Alex" :why "promised" :by "operator"
                     :due-at (format nil "~aT~a" (subseq (iso8601 due) 0 10) (subseq (iso8601 due) 11 16))))
      ;; Short gap (20m < 60m): no arrival note.
      (advance 1200)
      (let ((t-short (request-thought k "work" "quick check" :audience "operator")))
        (is (not (search "Arrival note" (%task-of k t-short))) "short gap produces no arrival note")
        (sql-exec (kernel-db k) "UPDATE thoughts SET status='ended' WHERE id=?1" t-short))
      ;; Real gap (2h) with a signal arriving in the gap.
      (advance 3600)
      (pai-v3.mind:note-now-signal k :kind "watch" :source-kind "watch"
                                     :audience "operator" :sensitivity "operator-only"
                                     :salience 0.7d0 :summary "Mail arrived from Alex")
      (advance 3600)
      (let ((peer (request-thought k "private" "peer check" :audience "peer:beta"))
            (t-after (request-thought k "responding" "back now" :audience "operator")))
        (is (not (search "Arrival note" (%task-of k peer))) "never shown to non-operator audience")
        (let ((task1 (%task-of k t-after))
              (task2 (%task-of k t-after)))
          (is (eql 0 (search "Arrival note (after a 2.0 hours gap" task1)) "placed at task head with gap duration")
          (is (search "Mail arrived from Alex" task1) "summarizes what arrived during the gap")
          (is (search "Send quarterly summary to Alex" task1) "carries active commitment across the gap")
          (is (search "not a memory of the time between" task1) "explicitly framed as a ledger check")
          (is (equal task1 task2) "identical across steps of the same thought")))
      ;; When a restart receipt is active on the next thought, the receipt owns position 0.
      (advance 7200)
      (record-boot-receipt k :fingerprint (%fp))
      (let ((t-boot (request-thought k "work" "after restart" :audience "operator")))
        (is (eql 0 (search "Restart receipt" (%task-of k t-boot))) "restart receipt stays at index 0")
        (is (not (search "Arrival note" (%task-of k t-boot))) "no redundant arrival header on boot")))))

(run-suite "api-continuity")
