#lang racket/base

;; The headless engine against a stand-in: a reply is read to the end;
;; an engine that answers and never exits is ended by the idle timeout
;; and its reply still counts.

(require rackunit
         racket/file
         racket/path
         racket/runtime-path
         "acp.rkt"
         "headless.rkt")

(define-runtime-path fake-agent "headless-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))
(define cmd (list racket-exe (path->string fake-agent)))

(define scratch (make-temporary-file "troupe-headless~a" #f (find-system-path 'temp-dir)))
(delete-file scratch) (make-directory scratch)

(define r (headless-turn! cmd "hello" scratch #f "auto" '() "c1"))
(check-equal? (hash-ref r 'text) "fresh")
(check-equal? (hash-ref r 'stopReason) "end_turn")

(define r2 (headless-turn! cmd "again" scratch (hash-ref r 'sessionId) "auto" '() "c1"))
(check-equal? (hash-ref r2 'text) "resumed")

;; The hanging stand-in answers at once, so on a slow machine the
;; one-second window measures its silence and not the start of the
;; interpreter; where no shell answers at once the window is wider.
(define hang-on-windows? (eq? (system-path-convention-type) 'windows))
(define hang-cmd
  (if hang-on-windows?
      cmd
      (list "/bin/sh" "-c" "echo '{\"response\":\"fresh\",\"sessionId\":\"fake-session\"}'; sleep 60")))
(parameterize ([acp-idle-timeout (if hang-on-windows? 12 1)])
  (define r3 (headless-turn! hang-cmd "hello" scratch #f "auto"
                             (list (cons "FAKE_HANG_AFTER_REPLY" "1")) "c1"))
  (check-equal? (hash-ref r3 'text) "fresh")
  (check-equal? (hash-ref r3 'stopReason) "idle_timeout"))
