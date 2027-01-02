#lang racket/base
(require json rackunit racket/file racket/list racket/match racket/string
         "audit.rkt" "delivery.rkt" "agents.rkt" "chat.rkt" "history.rkt")

(define root (make-temporary-file "troupe-fixture~a" 'directory))
(define roster
  (for/list ([id '("plan" "write" "fix" "review")])
    (agent id id "local" (string-append "model-" id) 'idle "" "" #f)))
(define config
  (hasheq 'account "owner" 'repo "owner/demo" 'inbox "plan" 'autoMerge #t
          'roles (hasheq 'planner "plan" 'developer "write" 'repair "fix" 'reviewer "review")
          'checks '("test") 'scope "contract"
          'files '("src/item.rkt")))
(define owner (hasheq 'login "owner"))
(define sha (make-string 40 #\a))
(define state #f)
(define body "")
(define pr? #f)
(define merged? #f)
(define closed? #f)
(define conclusion 'null)
(define models '())
(define commits 1)
(define (item)
  (hasheq 'number 7 'body body 'user owner 'title "small task" 'html_url "url"
          'state "open" 'labels (list (hasheq 'name state))))
(define (pr)
  (hasheq 'number 8 'body "<!-- troupe-delivery-v1 -->\nRefs #7" 'state "open" 'draft #f
          'commits commits 'changed_files 1 'merged merged? 'merge_commit_sha sha 'user owner 'html_url "pr"
          'mergeable_state "clean" 'base (hasheq 'ref "main" 'sha "base")
          'head (hasheq 'ref "7-troupe" 'sha sha 'repo (hasheq 'full_name "owner/demo"))))
(define (job)
  (hasheq 'name "test" 'head_sha sha 'status (if (eq? conclusion 'null) "queued" "completed")
          'conclusion conclusion 'app (hasheq 'slug "github-actions") 'html_url "run"))
(define (fake-command name args)
  (match (cons name args)
    [(list "gh" "api" "user" _ ...) "owner"]
    [(list "gh" "api" "--paginate" _ ...)
     (jsexpr->string (list (if (or (not state) closed?) '() (list (item)))))]
    [(list "gh" "api" path)
     (jsexpr->string
      (cond [(string-contains? path "/issues/7") (item)]
            [(string-contains? path "/pulls?") (if pr? (list (pr)) '())]
            [(string-contains? path "/files?") (list (hasheq 'filename "src/item.rkt" 'patch "+ok" 'status "modified"))]
            [(string-suffix? path "/pulls/8") (pr)]
            [(string-contains? path "/check-runs?") (hasheq 'total_count 1 'check_runs (list (job)))]
            [(string-suffix? path "/status") (hasheq 'total_count 0)]
            [else (error 'fixture path)]))]
    [(list "gh" "label" "list" _ ...)
     (jsexpr->string (map (lambda (name) (hasheq 'name name)) '("ready" "in-progress" "review" "needs-owner" "done")))]
    [(list "gh" "issue" "create" _ ...) (set! body (last args)) (set! state "ready") "issue 7"]
    [(list "gh" "issue" "edit" _ ...)
     (check-equal? (second (member "--remove-label" args)) state)
     (set! state (last args)) ""]
    [(list "gh" "issue" "close" _ ...) (set! closed? #t) ""]
    [(list "gh" "issue" "comment" _ ...) ""]
    [(list "gh" "repo" "clone" _ ...) (make-directory "demo") ""]
    [(list "git" "worktree" "add" "-b" _ path _) (make-directory path) ""]
    [(list "git" "rev-parse" "HEAD") sha]
    [(list "git" "push" _ ...) (when pr? (set! commits (add1 commits)) (set! sha (make-string 40 #\b))) ""]
    [(list "git" _ ...) ""]
    [(list "gh" "pr" "create" _ ...) (set! pr? #t) "PR 8"]
    [(list "gh" "pr" "comment" _ ...) ""]
    [(list "gh" "pr" "merge" _ ...)
     (check-equal? (last args) sha) (check-not-false (member "--match-head-commit" args))
     (set! merged? #t) ""]
    [_ (error 'fixture "unexpected call ~a" args)]))
;; The stand-in turn stands in for the member's engine: it records the role
;; encoded in the delivery conversation and answers like the engine would.
(define (stand-in-turn engine conversation prompt)
  (check-equal? engine "local")
  (define role (third (string-split conversation "-")))
  (set! models (cons role models))
  (jsexpr->string
   (cond [(equal? role "planner")
          (hasheq 'goal "goal" 'title "small task" 'tasks '("implement") 'criteria '("restart") 'decision "")]
         [(equal? role "reviewer") (hasheq 'verdict "passed" 'sha sha 'reason "checks passed")]
         [else (hasheq 'files (list (hasheq 'path "src/item.rkt" 'content "ok")))])))
(define (tick [c config]) (delivery-tick! c roster))
(define (say s) (delivery-message! config roster "owner-session" s))
(parameterize ([delivery-file (build-path root "delivery.json")]
               [current-delivery-command fake-command]
               [current-turn stand-in-turn]
               [current-launcher (lambda (id) (and (equal? id "local") (list "stand-in")))]
               [current-workspace root])
  (check-false (delivery-config))
  (check-exn exn:fail? (lambda () (tick (hash-remove config 'roles))))
  (check-exn exn:fail? (lambda () (tick (hash-set config 'scope "ui"))))
  (check-exn exn:fail? (lambda () (tick (hash-set config 'roles (hash-set (hash-ref config 'roles) 'reviewer "write")))))
  (check-equal? (tick) '())
  (check-equal? models '())
  (check-true (string-contains? (say "I keep losing changes") "restart"))
  (check-false state)
  (check-exn exn:fail? (lambda () (delivery-message! config roster "another" "确认")))
  (check-equal? (say "确认") "issue 7")
  (check-exn exn:fail? (lambda () (say "确认")))
  (void (tick))
  (check-true pr?)
  (check-equal? state "review")
  (void (tick))
  (check-equal? models '("developer" "planner"))
  (set! conclusion "failure")
  (void (tick))
  (check-equal? commits 2)
  (check-equal? (car models) "repair")
  (set! conclusion "success")
  (void (tick (hash-remove config 'autoMerge)))
  (check-equal? state "needs-owner")
  (check-false merged?)
  (check-exn exn:fail? (lambda () (say (string-append "合并 #7 " (make-string 40 #\c)))))
  (void (say (string-append "合并 #7 " sha)))
  (check-true merged?)
  (check-false closed?)
  (void (tick))
  (check-true closed?)
  (check-equal? (tick) '())
  (set! closed? #f) (set! state "review") (set! merged? #f)
  (set! commits 3) (set! conclusion "failure")
  (void (tick))
  (check-equal? state "needs-owner")
  (set! state "review") (set! conclusion "success")
  (void (tick))
  (check-true merged?))
;; Unattended arguments: only an engine that registers them (Doubao) can
;; get them, delivery.json decides per engine and per member (default off),
;; the option is never inherited from the environment, and every use is
;; audited with the turn's role and, for a change, its worktree.
(define doubao-writer (agent "db-writer" "Doubao writer" "doubao" "default" 'idle "" "" #f))
(define doubao-roster (cons doubao-writer roster))
(define (with-doubao-role c role)
  (hash-set c 'roles (hash-set (hash-ref c 'roles) role "db-writer")))
(define doubao-config (hash-set (with-doubao-role config 'developer) 'bypassPermissions (hasheq 'default #t)))
(define audit-path (build-path root "audit.jsonl"))
(define (any-engine-turn engine conversation prompt)
  (jsexpr->string
   (cond [(string-contains? conversation "-planner-")
          (hasheq 'goal "goal" 'title "small task" 'tasks '("implement") 'criteria '("restart") 'decision "")]
         [(string-contains? conversation "-reviewer-") (hasheq 'verdict "passed" 'sha sha 'reason "checks passed")]
         [else (hasheq 'files (list (hasheq 'path "src/item.rkt" 'content "ok")))])))
(parameterize ([delivery-file (build-path root "delivery.json")]
               [current-delivery-command fake-command]
               [current-turn any-engine-turn]
               [current-launcher (lambda (id) (and (member id '("local" "doubao")) (list "stand-in")))]
               [current-workspace root]
               [audit-file audit-path])
  (define (writer c) (findf (lambda (a) (equal? (agent-id a) (hash-ref (hash-ref c 'roles) 'developer))) doubao-roster))
  (check-false (bypass-permissions? config (writer config)))
  (check-false (bypass-permissions? config (writer doubao-config)))
  (check-true (bypass-permissions? doubao-config (writer doubao-config)))
  (check-false (bypass-permissions? (hash-set doubao-config 'bypassPermissions (hasheq 'default #f))
                                    (writer doubao-config)))
  (check-false (bypass-permissions? (hash-set doubao-config 'bypassPermissions (hasheq 'engines (hasheq "doubao" #f)))
                                    (writer doubao-config)))
  (check-false (bypass-permissions? (hash-set doubao-config 'bypassPermissions (hasheq 'members (hasheq "db-writer" #f)))
                                    (writer doubao-config)))
  (check-true (bypass-permissions?
               (hash-set doubao-config 'bypassPermissions (hasheq 'engines (hasheq "doubao" #f)
                                                                  'members (hasheq "db-writer" #t)))
               (writer doubao-config)))
  (set! state "ready") (set! pr? #f) (set! merged? #f) (set! closed? #f)
  (set! commits 1) (set! conclusion 'null)
  (void (delivery-tick! doubao-config doubao-roster))
  (define records (audit-records))
  (check-equal? (length records) 1)
  (define details (hash-ref (car records) 'details))
  (check-equal? (hash-ref (car records) 'event) "engine-unattended-arguments")
  (check-equal? (hash-ref details 'engine) "doubao")
  (check-equal? (hash-ref details 'member) "db-writer")
  (check-equal? (hash-ref details 'role) "developer")
  (check-equal? (hash-ref details 'arguments) '("--permission-mode" "bypass_permissions"))
  (check-true (string-suffix? (hash-ref details 'worktree) "7-troupe"))
  ;; A planning turn on Doubao is audited without a worktree; with the
  ;; option off for the engine nothing is appended and the engine still
  ;; answers.
  (void (delivery-message! (with-doubao-role doubao-config 'planner) doubao-roster "owner-session" "an idea"))
  (check-equal? (length (audit-records)) 2)
  (check-false (hash-ref (hash-ref (cadr (audit-records)) 'details) 'worktree))
  (check-true (string-contains? (delivery-message! (hash-set (with-doubao-role doubao-config 'planner)
                                                            'bypassPermissions (hasheq 'engines (hasheq "doubao" #f)))
                                                  doubao-roster "owner-session" "an idea")
                                "small task"))
  (check-equal? (length (audit-records)) 2)
  (set! conclusion "success"))
(for ([unsafe '("../main.rkt" ".github/workflows/ci.yml" "secrets.ini" "macos/file" "C:/x")])
  (check-false (check-path unsafe)))
(check-equal? (gate-state '("test") '()) 'missing)
(check-equal? (gate-state '("test") (list (job) (job))) 'missing)
(check-equal? (gate-state '("test") (list (hash-set (job) 'conclusion "skipped"))) 'blocked)
(check-equal? (hash-ref (reply-json "{\"a\":1}") 'a) 1)
(check-equal? (hash-ref (reply-json "Here it is:\n```json\n{\"a\": {\"b\": 2}}\n```\ndone") 'a) (hasheq 'b 2))
(check-false (reply-json "no object here"))
(check-false (reply-json "{\"a\":"))
;; The default turn is the real chat turn: a headless engine launched by
;; the launcher answers through chat-turn! and the reply text is returned.
(define exe (path->string (find-executable-path "racket")))
(parameterize ([current-launcher
                (lambda (id)
                  (list exe "-e"
                        "(begin (require json) (displayln (jsexpr->string (hash (quote response) \"{\\\"ok\\\":true}\" (quote sessionId) \"s1\"))))"
                        "--"))]
               [current-workspace root]
               [current-history-dir (build-path root "history")])
  (check-equal? (hash-ref (reply-json (turn "zcode" "delivery-demo-planner-1" "p")) 'ok) #t))
(delete-directory/files root)
