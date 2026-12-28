#lang racket/base
(require json rackunit racket/file racket/list racket/match racket/string
         "delivery.rkt" "agents.rkt" (prefix-in adapter: "../engines/delivery.rkt"))

(define root (make-temporary-file "troupe-fixture~a" 'directory))
(define roster
  (for/list ([id '("plan" "write" "fix" "review")])
    (agent id id "local" (string-append "model-" id) 'idle "" "" #f)))
(define config
  (hasheq 'account "owner" 'repo "owner/demo" 'inbox "plan" 'autoMerge #t
          'roles (hasheq 'planner "plan" 'developer "write" 'repair "fix" 'reviewer "review")
          'checks '("test") 'adapters (hasheq 'local 19000) 'scope "contract"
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
(define (completion port model system prompt images)
  (check-equal? port 19000)
  (set! models (cons model models))
  (cond [(equal? model "model-plan")
         (hasheq 'goal "goal" 'title "small task" 'tasks '("implement") 'criteria '("restart") 'decision "")]
        [(equal? model "model-review") (hasheq 'verdict "passed" 'sha sha 'reason "checks passed")]
        [else (hasheq 'files (list (hasheq 'path "src/item.rkt" 'content "ok")))]))
(define (tick [c config]) (delivery-tick! c roster))
(define (say s) (delivery-message! config roster "owner-session" s))
(parameterize ([delivery-file (build-path root "delivery.json")]
               [current-delivery-command fake-command]
               [current-completion completion])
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
  (check-equal? models '("model-write" "model-plan"))
  (set! conclusion "failure")
  (void (tick))
  (check-equal? commits 2)
  (check-equal? (car models) "model-fix")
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
(for ([unsafe '("../main.rkt" ".github/workflows/ci.yml" "secrets.ini" "macos/file" "C:/x")])
  (check-false (check-path unsafe)))
(check-equal? (gate-state '("test") '()) 'missing)
(check-equal? (gate-state '("test") (list (job) (job))) 'missing)
(check-equal? (gate-state '("test") (list (hash-set (job) 'conclusion "skipped"))) 'blocked)
(define exe (path->string (find-executable-path "racket")))
(define command (list exe "-e" "(begin (require json) (write-json (read-json)))" "--" "{model}"))
(check-true (adapter:adapter? command))
(check-equal? (hash-ref (adapter:complete command "chosen" "" "text" '()) 'model) "chosen")
(delete-directory/files root)
