#lang racket/base

;; Applications: the files are the truth, a version is a copy kept when
;; they change, a brief builds through the owning agent's turn.

(require rackunit
         racket/file
         racket/list
         racket/string
         (only-in "history.rkt" current-history-dir)
         (only-in "account-id.rkt" current-workspace-id)
         (only-in "ops.rkt" current-agents)
         "apps.rkt")

(define root (make-temporary-file "troupe-apps-~a" 'directory))
(define work (build-path root "work"))
(make-directory* work)

;; The turn runner stands in for an engine: it records what it was
;; asked and does what the test says.
(define turns '())
;; The account/workspace scope the build thread saw, captured per turn.
(define seen-scope '())
(define turn-action (make-parameter void))
(define board-text "<p>board</p>")

;; Waits until the app's turn ended (building means a turn runs).
(define (wait-app id)
  (let loop ([n 0])
    (when (and (< n 100) (equal? (application-status (find-app id)) "building"))
      (sleep 0.1)
      (loop (add1 n)))))


(define (fake-turn agent conversation text)
  (set! turns (append turns (list (list agent conversation text))))
  (set! seen-scope (append seen-scope (list (cons (current-workspace-id) (current-history-dir)))))
  ((turn-action) text))

(parameterize ([current-history-dir work]
               [current-workspace-id "ws-test"]
               [current-apps-file (build-path root "apps.json")]
               [current-app-build-turn! fake-turn]
               [turn-action (lambda (text)
                              (make-directory* (build-path work "c1" "apps" "board"))
                              (set! board-text (string-append board-text "x"))
                              (with-output-to-file (build-path work "c1" "apps" "board" "index.html") #:exists 'replace (lambda () (display board-text))))])
  (apps-reset!)
  (define conv (build-path work "c1"))
  (make-directory* (build-path conv "tools" "kanban"))
  (with-output-to-file (build-path conv "tools" "kanban" "index.html") #:exists 'replace (lambda () (display "<p>v1</p>")))

  ;; from: a directory that already exists becomes version 1 at once.
  (define kanban (application-create! "Kanban" "Merges" "" "assistant" "c1" "tools/kanban" #f))
  (check-pred application? kanban)
  (check-equal? (application-status kanban) "ready")
  (check-equal? (application-version kanban) 1)
  (check-equal? (length (application-versions kanban)) 1)
  (check-equal? (application-id kanban) "kanban")
  (check-equal? (hash-ref (application-read kanban) 'text) "<p>v1</p>")
  (check-equal? turns '())

  ;; A name is unique whatever its case; one of from or brief; a source
  ;; stays inside the conversation.
  (check-equal? (application-create! "kanban" "" "" "assistant" "c1" "tools/kanban" #f) 'name-taken)
  (check-equal? (application-create! "Other" "" "" "assistant" "c1" #f #f) 'no-way)
  (check-equal? (application-create! "Other" "" "" "assistant" "c1" "../escape" #f) 'bad-source)
  (check-equal? (application-create! "Other" "" "" "assistant" "c1" "C:/x" #f) 'bad-source)
  ;; A blank name defaults to 新应用 and auto-numbers on collision; an
  ;; explicit duplicate is still refused.
  (define blank-one (application-create! "  " "" "" "assistant" "c1" "tools/kanban" #f))
  (check-equal? (application-name blank-one) "新应用")
  (define blank-two (application-create! "" "" "" "assistant" "c1" "tools" #f))
  (check-equal? (application-name blank-two) "新应用 2")

  ;; A directory without an entry page cannot be opened.
  (define empty-dir (application-create! "Empty" "" "" "assistant" "c1" "tools" #f))
  (check-equal? (application-status empty-dir) "failed")
  (check-false (application-read empty-dir))

  ;; A change in the files is kept as the next version on the next look.
  (sleep 1.1)
  (with-output-to-file (build-path conv "tools" "kanban" "index.html") #:exists 'replace (lambda () (display "<p>v2</p>")))
  (define kanban2 (application-sync! (find-app "kanban")))
  (check-equal? (application-version kanban2) 2)
  (check-equal? (length (application-versions kanban2)) 2)
  (check-equal? (hash-ref (application-read kanban2) 'text) "<p>v2</p>")
  (check-equal? (hash-ref (application-read kanban2 1) 'text) "<p>v1</p>")
  ;; Looking again without a change keeps the versions as they are.
  (check-equal? (application-version (application-sync! kanban2)) 2)

  ;; Restoring a version puts its files back and keeps that as a version.
  (define kanban3 (application-restore! kanban2 1))
  (check-pred application? kanban3)
  (check-equal? (application-version kanban3) 3)
  (check-equal? (hash-ref (application-read kanban3) 'text) "<p>v1</p>")
  (check-equal? (application-restore! kanban3 9) 'not-found)

  ;; A brief builds through the owning agent's turn, in the app's own
  ;; conversation; the result is read back from the directory.
  (define board (application-create! "Board" "Weekly merges" "" "assistant" "c1" #f "a board of merges"))
  (check-equal? (application-status board) "building")
  (check-equal? (application-source board) "apps/board")
  (wait-app "board")
  (define board2 (find-app "board"))
  (check-equal? (application-status board2) "ready")
  (check-equal? (application-version board2) 1)
  (check-equal? (take (list-ref turns 0) 2) (list "assistant" "c1"))
  (check-regexp-match #rx"apps/board" (list-ref (list-ref turns 0) 2))
  (check-regexp-match #rx"a board of merges" (list-ref (list-ref turns 0) 2))
  ;; The build thread sees the caller's account/workspace scope, not the
  ;; installation defaults.
  (check-equal? (caar seen-scope) "ws-test")
  (check-equal? (cdar seen-scope) work)

  ;; A change request is one more turn in the same conversation: the
  ;; turn writes the files again, so the change is kept as a version.
  (define board3 (application-change! board2 "make it blue"))
  (check-equal? (application-status board3) "building")
  (wait-app "board")
  (define board4 (find-app "board"))
  (check-equal? (application-version board4) 2)
  (check-equal? (length turns) 2)
  ;; A turn that fails is kept on the app, with its error.
  (parameterize ([turn-action (lambda (text) (error "engine down"))])
    (application-change! board4 "make it red")
    (wait-app "board")
    (check-equal? (application-status (find-app "board")) "failed")
    (check-regexp-match #rx"engine down" (application-error (find-app "board"))))

  ;; A failed app can be retried: the build prompt runs again.
  (parameterize ([turn-action (lambda (text)
                                (make-directory* (build-path work "c1" "apps" "board"))
                                (with-output-to-file (build-path work "c1" "apps" "board" "index.html") #:exists 'replace (lambda () (display "<p>back</p>"))))])
    (define retry-outcome (application-retry! (find-app "board")))
    (check-pred application? retry-outcome)
    (wait-app "board")
    (check-equal? (application-status (find-app "board")) "ready"))

  ;; No online node: the build waits instead of starting a doomed turn.
  (parameterize ([current-app-can-run? (lambda (agent) #f)])
    (define waiting-app (application-create! "Waiting" "" "" "assistant" "c1" #f "build me"))
    (check-equal? (application-status waiting-app) "waiting"))
  ;; Once a node can run it, retry starts the turn.
  (parameterize ([current-app-can-run? (lambda (agent) #t)])
    (define w2 (application-retry! (find-app "waiting")))
    (check-equal? (application-status w2) "building")
    (wait-app "waiting"))

  ;; A building record with no running turn was interrupted: reconcile marks
  ;; it failed with a retry prompt instead of hanging at 制作中.
  (define orphan (application "orphan" "Orphan" "" "" "assistant" "c1" "apps/orphan" "building" 0 '() "" #f #f ""))
  (apps-store! orphan)
  (check-equal? (application-status (find-app "orphan")) "building")
  (apps-reconcile!)
  (check-equal? (application-status (find-app "orphan")) "failed")
  (check-equal? (application-error (find-app "orphan")) "构建被中断，请重试")

  ;; Settings change; a new directory is looked at afresh; a name that
  ;; is taken is refused.
  (check-equal? (application-update! (find-app "kanban") #:name "Board") 'name-taken)
  (define renamed (application-update! (find-app "kanban") #:name "Kanban 2" #:description "All merges"))
  (check-equal? (application-name renamed) "Kanban 2")
  (check-equal? (application-description renamed) "All merges")
  (define moved (application-update! renamed #:from "apps/board"))
  (check-equal? (application-source moved) "apps/board")
  (check-equal? (application-version moved) (add1 (application-version renamed)))

  ;; Archived apps leave the list but keep their record.
  (application-set-archived! (find-app "empty") #t)
  (check-false (for/or ([a (in-list (apps-listed))]) (string=? (application-id a) "empty")))
  (check-pred application? (find-app "empty"))

  ;; The records survive a reload.
  (define before (length (apps-all)))
  (define reloaded (apps-load))
  (check-equal? (length reloaded) before)
  (define kanban-reloaded (for/first ([a (in-list reloaded)] #:when (string=? (application-id a) "kanban")) a))
  (check-equal? (application-name kanban-reloaded) "Kanban 2")
  (check-equal? (application-version kanban-reloaded) (application-version moved))

  ;; A relative path is accepted, an escape is not.
  (check-true (source-valid? "apps/board"))
  (check-false (source-valid? ".."))
  (check-false (source-valid? "a/../b"))
  (check-false (source-valid? "")))

(delete-directory/files root)
