#lang racket/base

;; The ACP client against a stand-in engine process: the handshake, a
;; session, a turn whose text arrives through updates, a permission
;; request answered from the client's callback, and a missing engine
;; reported as not installed.

(require json
         rackunit
         racket/file
         racket/path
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

  ;; The fake agent writes what it was asked into its cwd; a temporary
  ;; directory, so the source tree stays clean.
  (define cwd (make-temporary-directory "troupe-acp~a"))
  (define session (acp-new-session c cwd))
  (check-equal? session "fake-session")

  (define result (acp-prompt c session "ping"))
  (check-equal? (hash-ref result 'stopReason) "end_turn")
  ;; The engine saw the owner's choice.
  (check-equal? (hash-ref result 'outcome) "allow")
  (check-equal? chunks '("pong"))
  (check-true (and (pair? asked)
                   (equal? (hash-ref (hash-ref (car asked) 'toolCall) 'toolCallId) "t1")))
  (define (read-prompt-file) (file->string (build-path cwd "prompt.txt")))
  (check-equal? (string-trim (read-prompt-file)) "ping")
  (delete-directory/files cwd)

  (acp-cancel! c session)
  (acp-close c)
  (check-false (acp-conn-alive? c)))

;; A model on session/new is sent as the `model` parameter.
(define c-model
  (acp-open (list racket-exe (path->string fake-agent))
            #:on-update void #:on-permission (lambda (_) #f)))
(acp-initialize! c-model)
(define model-cwd (make-temporary-directory "troupe-acp-model~a"))
(define model-session (acp-new-session c-model model-cwd '() "codex-test"))
(check-equal? model-session "fake-session")
(check-equal? (string-trim (file->string (build-path model-cwd "model.txt"))) "codex-test")
(acp-close c-model)
(delete-directory/files model-cwd)

;; A server that rejects the model field gets session/new again without
;; it; the engine keeps its own configured model.
(putenv "FAKE_REJECT_MODEL" "1")
(define c-rej
  (acp-open (list racket-exe (path->string fake-agent))
            #:on-update void #:on-permission (lambda (_) #f)))
(acp-initialize! c-rej)
(define rej-cwd (make-temporary-directory "troupe-acp-rej~a"))
(define rej-session (acp-new-session c-rej rej-cwd '() "rejected-model"))
(check-equal? rej-session "fake-session")
(acp-close c-rej)
(delete-directory/files rej-cwd)
(putenv "FAKE_REJECT_MODEL" "0")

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
    (reagent-engine! "troupe-cached-engine" exe)
    (check-equal? (engine-executable "troupe-cached-engine") exe)
    ;; A recorded path that has since disappeared is not an engine.
    (delete-file exe)
    (check-false (engine-executable "troupe-cached-engine"))))

;; A process started without the basics gets the recorded ones; a value
;; it already has is left alone.
(let ([cache (make-temporary-file "troupe-engines~a.json")])
  (parameterize ([current-engine-cache-file cache])
    (remember-launch-environment!)
    (define f (build-path (path-only cache) "environment.json"))
    (check-true (file-exists? f))
    (check-equal? (hash-ref (with-input-from-file f read-json) 'PATH) (getenv "PATH"))
    ;; A name the record has and the process lacks is set; one it already
    ;; has is left alone.
    (with-output-to-file f
      (lambda () (write-json (hasheq 'TROUPE_TEST_BASIC "recorded" 'TROUPE_TEST_KEPT "recorded")))
      #:exists 'truncate)
    (putenv "TROUPE_TEST_BASIC" "kept")
    (adopt-launch-environment!)
    (check-equal? (getenv "TROUPE_TEST_BASIC") "kept")
    (check-equal? (getenv "TROUPE_TEST_KEPT") "recorded")))

;; A turn that goes silent past the idle timeout ends with an
;; exn:fail:acp:idle, the engine process is ended, and a new connection
;; takes the next prompt.
(let* ([fake-agent (path->string fake-agent)])
  (define (fresh) (acp-open (list racket-exe fake-agent) #:on-permission (lambda (_) "allow")))
  (parameterize ([acp-idle-timeout 1])
    (define stuck (fresh))
    (define session (acp-new-session stuck (find-system-path 'temp-dir) '() #f))
    (define started (current-inexact-milliseconds))
    (define err
      (with-handlers ([exn:fail:acp:idle? (lambda (e) e)])
        (acp-prompt stuck session "hang please")
        #f))
    (check-true (and (exn:fail:acp:idle? err) (string-contains? (exn-message err) "no output")))
    (check-false (acp-conn-alive? stuck))
    (check-true (< (- (current-inexact-milliseconds) started) 20000))
    ;; The node keeps taking jobs: a new engine answers.
    (define next (fresh))
    (define s2 (acp-new-session next (find-system-path 'temp-dir) '() #f))
    (define r (acp-prompt next s2 "ping"))
    (check-equal? (hash-ref r 'stopReason) "end_turn")
    (acp-close next)))
