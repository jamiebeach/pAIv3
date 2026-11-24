(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

(defun sample-document (&optional (title "Field notes"))
  (obj "title" title "subtitle" "A small useful thing" "theme" "forest" "layout" "report"
       "sections" (list (obj "heading" "The next step" "text" "Observe. Make. Share."))))

(deftest drafts-revise-without-losing-the-delivered-version
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "responding" "Synthetic document request"))
           (a (pai-v3.mind::save-document k thought (sample-document)))
           (id (obj-get a "artifact_id")) (v1 (obj-get a "revision")))
      (is (equal "draft" (obj-get a "state")))
      (is (null (sql-value (kernel-db k) "SELECT 1 FROM working_dialogue WHERE kind=?1 LIMIT 1" "notice")))
      (pai-v3.mind::set-artifact-state k thought id v1 "kept" "For later")
      (pai-v3.mind::set-artifact-state k thought id v1 "delivered" "Here are the field notes.")
      (pai-v3.mind::set-artifact-state k thought id v1 "delivered" "Retry after interruption")
      (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM working_dialogue WHERE kind=?1 LIMIT 1" "notice")))
      (is (search (format nil "revision=~d" v1)
                  (sql-value (kernel-db k) "SELECT rendered FROM working_dialogue WHERE kind=?1 LIMIT 1" "notice")))
      (let* ((b (pai-v3.mind::save-document k thought (sample-document "Revised notes") id))
             (old (pai-v3.mind::artifact-row k id v1)))
        (is (> (obj-get b "revision") v1))
        (is (equal "draft" (obj-get b "state")))
        (is (equal "delivered" (seventh old)))
        (is (search "Field notes" (second (pai-v3.mind::artifact-content k old))))))))

(deftest documents-embed-owned-images-and-escape-every-text-field
  (with-temp-kernel (k)
    (let* ((image (pai-v3.mind::store-image k "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jJz0AAAAASUVORK5CYII="))
           (doc (obj "title" "<script>alert(1)</script>" "theme" "rose" "layout" "card"
                     "sections" (list (obj "text" "<iframe src=https://example.test>"
                                           "image_id" image "caption" "\" onload=bad <tag>"))))
           (html (pai-v3.mind::render-document k doc)))
      (is (search "data:image/png;base64," html))
      (is (not (search "<script>" html)))
      (is (not (search "<iframe " html)))
      (is (search "&lt;script&gt;" html))
      (is (search "&quot;" html))
      (is (search "default-src 'none'" html))
      (setf (gethash "theme" doc) "url(https://example.test)")
      (signals error (pai-v3.mind::render-document k doc)))))

(deftest rejected-documents-do-not-create-ledger-records
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "responding" "Synthetic request"))
           (doc (sample-document)) (before (ledger-head k)))
      (setf (gethash "image_id" (first (obj-get doc "sections"))) "missing")
      (signals error (pai-v3.mind::save-document k thought doc))
      (is (= before (ledger-head k)))
      (is (null (pai-v3.mind::artifact-list k))))))

(deftest peer-stimulated-private-thinking-can-create-private-artifacts
  (with-temp-kernel (k)
    (let ((peer (request-thought k "work" "Synthetic peer request" :audience "peer:beta"))
          (tool (gethash "document" pai-v3.mind::*tools*)))
      (is (pai-v3.mind::tool-available-p tool (thought-row k peer)))
      (is (not (pai-v3.mind::tool-available-p tool (list :audience "peer:beta" :communicating t))))
      (is (stringp (funcall (pai-v3.mind::tool-run tool) k peer (obj "action" "list"))))
      (is (obj-get (pai-v3.mind::save-document k peer (sample-document)) "artifact_id")))))

(deftest docket-runs-link-documents-to-their-work-and-can-resume-source
  (with-temp-kernel (k)
    (let* ((work (open-work k :title "A field guide" :purpose "Produce guide" :operator-benefit "A useful reference" :next-step "Draft it"))
           (thought (pai-v3.mind::%start-work k))
           (doc (pai-v3.mind::save-document k thought (sample-document))))
      (is (equal work (obj-get doc "work_id")))
      (is (= 1 (length (pai-v3.mind::artifact-list k work))))
      (let* ((row (pai-v3.mind::artifact-row k (obj-get doc "artifact_id")))
             (source (json-parse (first (pai-v3.mind::artifact-content k row)))))
        (is (equal "Observe. Make. Share." (obj-get (first (obj-get source "sections")) "text")))))))

(deftest restart-preserves-provenance-and-content-in-separate-blob-store
  (let ((path (temp-path)) (blob-path (temp-path)) (id nil) (revision nil))
    (let ((pai-v3.mind::*image-store* (db-open blob-path :key *test-key*)))
      (unwind-protect
           (progn
             (with-temp-kernel (k :path path)
               (let* ((thought (request-thought k "responding" "Make a document"))
                      (saved (pai-v3.mind::save-document k thought (sample-document))))
                 (setf id (obj-get saved "artifact_id") revision (obj-get saved "revision"))
                 (is (null (sql-value (kernel-db k) "SELECT name FROM sqlite_master WHERE name=?1 LIMIT 1" "artifact_blobs")))
                 (is (not (search "Observe. Make. Share." (json-encode (event-payload (event-by-id k revision))))))))
             (with-temp-kernel (k :path path)
               (let ((row (pai-v3.mind::artifact-row k id revision)))
                 (is row)
                 (is (search "Observe. Make. Share." (second (pai-v3.mind::artifact-content k row)))))))
        (db-close pai-v3.mind::*image-store*)))))

(deftest deliver-with-the-document-itself-saves-and-delivers-in-one-call
  ;; Alpha, v3-v86: the morning brief called deliver with the whole document and
  ;; no revision, got an error, and ended as if delivered.
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "work" "Make the morning brief" :audience "operator"))
           (run (lambda (args) (json-parse (funcall (pai-v3.mind::tool-run (gethash "document" pai-v3.mind::*tools*)) k thought args))))
           (out (funcall run (obj "action" "deliver" "note" "Your brief for today."
                                  "document" (obj "title" "Morning brief" "sections" (list (obj "heading" "Today" "text" "A quiet day.")))))))
      (is (stringp (obj-get out "artifact_id")) "it was saved")
      (is (equal "delivered" (obj-get out "state")) "and delivered, in one call")
      (is (sql-value (kernel-db k) "SELECT 1 FROM working_dialogue WHERE kind=?1 LIMIT 1" "notice") "the operator is told"))
    (let* ((thought (request-thought k "work" "x" :audience "operator"))
           (err (handler-case (funcall (pai-v3.mind::tool-run (gethash "document" pai-v3.mind::*tools*)) k thought (obj "action" "deliver" "note" "n"))
                  (error (e) (princ-to-string e)))))
      (is (search "needs the revision a save returned" err) "with neither, it says what it needs"))))

(deftest missing-or-corrupt-content-cannot-be-delivered
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "responding" "Synthetic document"))
           (saved (pai-v3.mind::save-document k thought (sample-document)))
           (id (obj-get saved "artifact_id")) (revision (obj-get saved "revision"))
           (row (pai-v3.mind::artifact-row k id revision)) (before (ledger-head k)))
      (sql-exec (kernel-db k) "UPDATE artifact_blobs SET html=?2 WHERE digest=?1" (fourth row) "corrupt")
      (signals error (pai-v3.mind::set-artifact-state k thought id revision "delivered" "Ready"))
      (is (= before (ledger-head k)))
      (sql-exec (kernel-db k) "DELETE FROM artifact_blobs WHERE digest=?1" (fourth row))
      (signals error (pai-v3.mind::set-artifact-state k thought id revision "delivered" "Ready"))
      (is (= before (ledger-head k)))
      (is (equal "draft" (seventh (pai-v3.mind::artifact-row k id revision)))))))

;;; A draft left behind (bead v3-3td).

(defun end-thought (k id)
  (pai-v3.mind::conclude k (thought-row k id) "thought.ended" (obj "outcome" "concluded" "summary" "done") "done"))

(defun follow-ups (k)
  (sql-rows (kernel-db k) "SELECT id,origin,reason FROM thoughts WHERE reason LIKE ?1 ORDER BY id LIMIT 10"
            "A document I saved was left unsettled.%"))

(deftest a-thought-that-ends-with-an-undelivered-draft-is-followed-up-once
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "noticing" "Synthetic morning brief"))
           (a (pai-v3.mind::save-document k thought (sample-document "Morning brief"))))
      (end-thought k thought)
      (let ((f (follow-ups k)))
        (is (= 1 (length f)))
        (is (equal "noticing" (second (first f))) "in the same kind of thought")
        (is (search (obj-get a "artifact_id") (third (first f))))
        (is (search "Morning brief" (third (first f))))
        (end-thought k (first (first f)))
        (is (= 1 (length (follow-ups k))) "a follow-up never asks for another")))))

(deftest a-settled-or-superseded-draft-needs-no-follow-up
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "noticing" "Synthetic brief"))
           (a (pai-v3.mind::save-document k thought (sample-document)))
           (id (obj-get a "artifact_id")))
      (pai-v3.mind::set-artifact-state k thought id (obj-get a "revision") "kept" "For later")
      (end-thought k thought)
      (is (null (follow-ups k)) "kept")
      (let* ((second-thought (request-thought k "noticing" "Synthetic revision"))
             (b (pai-v3.mind::save-document k second-thought (sample-document "v2") id)))
        (pai-v3.mind::save-document k second-thought (sample-document "v3") id)
        (pai-v3.mind::set-artifact-state k second-thought id (1+ (obj-get b "revision")) "delivered" "Here it is.")
        (end-thought k second-thought)
        (is (null (follow-ups k)) "an older revision of a delivered document is not left behind")))))

(deftest a-wrap-up-is-told-what-it-already-saved
  ;; Bead v3-upq: a brief out of model calls wrote STATE=FAILED, "no artifact
  ;; saved", over a draft that had saved and was delivered a minute later.
  (with-temp-kernel (k)
    (let* ((thought (request-thought k "noticing" "Synthetic morning brief"))
           (a (pai-v3.mind::save-document k thought (sample-document "Morning brief")))
           (facts (funcall pai-v3.mind::*wrap-up-facts-hook* k (thought-row k thought))))
      (is (search (obj-get a "artifact_id") facts) "the saved draft is named")
      (is (search "do not report them as unsaved" facts))
      (pai-v3.mind::set-artifact-state k thought (obj-get a "artifact_id") (obj-get a "revision") "delivered" "Here.")
      (is (null (funcall pai-v3.mind::*wrap-up-facts-hook* k (thought-row k thought))) "nothing once it is settled"))))

(defun absence-judge (&key (calls (list 0)))
  "A Decisions provider that finds a text claiming the workspace unreachable
unsupported unless a call tried the workspace by its own path and failed."
  (make-provider-profile
   :name "affect-jev" :model "typesafe/jev-1.13" :base-url "https://openrouter.ai/api/v1" :secret "openrouter"
   :transport (lambda (url headers body &key timeout)
                (declare (ignore url headers timeout))
                (incf (car calls))
                (let* ((state (obj-get (json-parse body) "state"))
                       (reply (or (obj-get state "reply") ""))
                       (tried (format nil "~{~a ~}" (mapcar (lambda (c) (format nil "~a ~a" (obj-get c "arguments") (obj-get c "result")))
                                                            (coerce (or (obj-get state "calls_this_thought") #()) 'list))))
                       (level (if (and (search "couldn't reach" reply)
                                       (not (and (search "/home/pai/workspace" tried) (search "No such" tried))))
                                  0 2))
                       (answers (obj)))
                  (flet ((score (n)
                           (let ((p (obj)))
                             (dotimes (i 3) (setf (gethash (write-to-string i) p) (if (= i n) 1d0 0d0)))
                             (obj "type" "score" "score" n "probabilities" p))))
                    (dolist (q '("reply" "grounding" "repeat" "receipt")) (setf (gethash q answers) (score 2)))
                    (setf (gethash "absence" answers) (score level)))
                  (values 200 nil (json-encode (obj "model" "typesafe/jev-test" "answers" answers
                                                    "usage" (obj "input_tokens" 10 "output_tokens" 1 "cost" 0.000001))))))))

(deftest a-document-claiming-an-absence-nothing-tried-goes-back-once
  ;; The morning brief, 2026-11-23: "couldn't reach the workspace", after only a
  ;; host-folder tool was refused a different folder.
  (with-temp-kernel (k)
    (let* ((pai-v3.mind::*decision-profile* (absence-judge))
           (thought (request-thought k "responding" "Morning brief"))
           (run (lambda (args) (funcall (pai-v3.mind::tool-run (gethash "document" pai-v3.mind::*tools*)) k thought args)))
           (doc (obj "title" "Brief" "sections" (list (obj "heading" "Portfolio" "text" "I couldn't reach the workspace this run.")))))
      (let ((err (handler-case (progn (funcall run (obj "action" "deliver" "note" "Your brief." "document" doc)) nil)
                   (error (e) (princ-to-string e)))))
        (is (and err (search "Not delivered yet" err)) "it goes back with why"))
      (is (null (sql-value (kernel-db k) "SELECT 1 FROM working_dialogue WHERE kind='notice' LIMIT 1")) "nothing went out")
      (funcall run (obj "action" "deliver" "note" "Your brief." "document" doc))
      (is (sql-value (kernel-db k) "SELECT 1 FROM working_dialogue WHERE kind='notice' LIMIT 1") "asked once: the second try goes out")
      (let ((err (handler-case (progn (funcall run (obj "action" "deliver" "note" "Another." "document" (obj "title" "Other" "sections" (list (obj "heading" "x" "text" "I couldn't reach the workspace."))))) nil)
                   (error (e) (princ-to-string e)))))
        (is (and err (search "Not delivered yet" err)) "a different document is asked about on its own (Alpha)")))))

(deftest blank-section-image-ids-are-ignored-and-missing-ids-are-named
  ;; Alpha, v3-3qv: empty image_id="" on text-only sections threw "no stored image ",
  ;; leading the morning brief to drop its stored images and claim they failed to store.
  (with-temp-kernel (k)
    (let* ((img1 (pai-v3.mind::store-image k "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jJz0AAAAASUVORK5CYII="))
           (img2 (pai-v3.mind::store-image k "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
           (doc (obj "title" "Morning brief" "sections"
                     (list (obj "heading" "Lead" "text" "Dawn." "image_id" img1)
                           (obj "heading" "News" "text" "Quiet." "image_id" "")
                           (obj "heading" "Canada" "text" "Cold." "image_id" "   ")
                           (obj "heading" "Extra" "text" "More." "image_id" :null)
                           (obj "heading" "Gym" "text" "Rest day." "image_id" img2))))
           (html (pai-v3.mind::render-document k doc)))
      (is (search "<figure>" html) "stored images still embed")
      (is (= 2 (let ((n 0) (pos 0))
                 (loop while (setf pos (search "<figure>" html :start2 pos))
                       do (incf n) (incf pos 8))
                 n))
          "blank and null image_ids do not error or count as images"))
    (let* ((bad (obj "title" "Bad" "sections" (list (obj "heading" "Gym" "text" "x" "image_id" "deadbeef"))))
           (err (handler-case (progn (pai-v3.mind::render-document k bad) nil)
                  (error (e) (princ-to-string e)))))
      (is (and err (search "\"deadbeef\"" err) (search "\"Gym\"" err))
          "a real missing image_id quotes the id and names its section"))))

(deftest delivery-note-absence-claim-is-checked-even-when-body-is-clean
  ;; Alpha, v3-3qv: the false claim lived only in the delivery note, not the document body.
  (with-temp-kernel (k)
    (let* ((pai-v3.mind::*decision-profile* (absence-judge))
           (thought (request-thought k "responding" "Morning brief"))
           (run (lambda (args) (funcall (pai-v3.mind::tool-run (gethash "document" pai-v3.mind::*tools*)) k thought args)))
           (doc (obj "title" "Clean Brief" "sections" (list (obj "heading" "Today" "text" "Everything looks calm.")))))
      (let ((err (handler-case (progn (funcall run (obj "action" "deliver" "note" "I couldn't reach the workspace this run." "document" doc)) nil)
                   (error (e) (princ-to-string e)))))
        (is (and err (search "Not delivered yet" err)) "delivery note is checked against this thought's calls")))))

(run-suite "mind-artifacts")
