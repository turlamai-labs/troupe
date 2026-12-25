#lang racket/base

;; The ACP client against a stand-in engine process: the handshake, a
;; session, a turn whose text arrives through updates, a permission
;; request answered from the client's callback, and a missing engine
;; reported as not installed.

(require rackunit
         racket/file
         racket/runtime-path
         racket/string
         racket/system
         "acp.rkt")

(define-runtime-path fake-agent "acp-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))

(define chunks null)
(define asked null)
(define c
  (acp-open (list racket-exe (path->string fake-agent))
            #:on-update (lambda (params)
                          (define u (hash-ref params 'update (hasheq)))
                          (when (equal? (hash-ref u 'sessionUpdate #f) "agent_message_chunk")
                            (set! chunks (append chunks (list (hash-ref (hash-ref u 'content) 'text))))))
            #:on-permission (lambda (params)
                             (set! asked (list params))
                             "allow")))

(with-handlers ([exn:fail? (lambda (e) (acp-close c) (raise e))])
  (define hello (acp-initialize! c))
  (check-equal? (hash-ref hello 'protocolVersion) 1)

  (define session (acp-new-session c (current-directory)))
  (check-equal? session "fake-session")

  (define result (acp-prompt c session "ping"))
  (check-equal? (hash-ref result 'stopReason) "end_turn")
  ;; The engine saw the owner's choice.
  (check-equal? (hash-ref result 'outcome) "allow")
  (check-equal? chunks '("pong"))
  (check-true (and (pair? asked)
                   (equal? (hash-ref (hash-ref (car asked) 'toolCall) 'toolCallId) "t1")))

  (acp-cancel! c session)
  (acp-close c)
  (check-false (acp-conn-alive? c)))

;; An engine whose command is not on this machine fails to open, and the
;; failure is recognisable as "not installed".
(define not-installed
  (with-handlers ([exn:fail? (lambda (e) e)])
    (acp-open (list "troupe-no-such-engine"))))
(check-true (acp-not-installed? not-installed))

;; A path the app resolved once is found again when PATH no longer has
;; it, as happens to the MCP server an engine starts.
(let ([cache (make-temporary-file "troupe-engines~a.json")])
  (parameterize ([current-engine-cache-file cache])
    (define exe (make-temporary-file "troupe-cached-engine~a.exe"))
    (check-false (engine-executable "troupe-cached-engine"))
    (remember-engine! "troupe-cached-engine" exe)
    (check-equal? (engine-executable "troupe-cached-engine") exe)
    ;; A recorded path that has since disappeared is not an engine.
    (delete-file exe)
    (check-false (engine-executable "troupe-cached-engine"))))

;; A stripped PATH gets the recorded directories appended, keeping its own.
(let ([cache (make-temporary-file "troupe-engines~a.json")])
  (define full (getenv "PATH"))
  (define sep (if (eq? (system-type) 'windows) ";" ":"))
  (define extra (if (eq? (system-type) 'windows) "C:\\troupe-extra-bin" "/troupe-extra-bin"))
  (parameterize ([current-engine-cache-file cache])
    (putenv "PATH" (string-append full sep extra))
    (remember-launch-path!)
    (putenv "PATH" "C:\\Windows")
    (adopt-launch-path!)
    (define now (getenv "PATH"))
    (check-true (string-prefix? now "C:\\Windows;"))
    (check-true (string-suffix? now extra))
    (check-true (string-contains? now (car (string-split full sep))))
    (putenv "PATH" full)))
