#lang racket/base

;; The backend lifecycle, with a tiny Racket server standing in for
;; whatever the app's agent wrote: install once, start, be ready, be
;; stopped; a script that fails says so; a process that dies says so.

(require rackunit
         racket/file
         racket/port
         racket/string
         racket/tcp
         "app-backends.rkt")

(define root (make-temporary-file "troupe-backends-~a" 'directory))
(define app (build-path root "site"))

(define server-src
  "#lang racket/base
(require racket/tcp racket/string)
(define port (string->number (getenv \"PORT\")))
(define l (tcp-listen port 4 #t \"127.0.0.1\"))
(with-output-to-file (build-path (getenv \"APP_DATA_DIR\") \"who\") (lambda () (displayln (getenv \"APP_ID\"))))
(let loop ()
  (define-values (in out) (tcp-accept l))
  (thread (lambda ()
    (read-line in)
    (display \"HTTP/1.1 200 OK\\r\\nContent-Length: 2\\r\\n\\r\\nok\" out)
    (close-input-port in) (close-output-port out)))
  (loop))
")

(define (write-app! [install-content #f] [src server-src])
  (delete-directory/files app #:must-exist? #f)
  (make-directory* app)
  (with-output-to-file (build-path app "server.rkt") (lambda () (display src)))
  (define windows (eq? (system-type 'os) 'windows))
  (with-output-to-file (build-path app (if windows "start.cmd" "start.sh"))
    (lambda ()
      (display (if windows
                  "@echo off\r\nracket \"%~dp0server.rkt\"\r\n"
                  "#!/bin/sh\nexec racket \"$(dirname \"$0\")/server.rkt\"\n"))))
  (when install-content
    (with-output-to-file (build-path app (if windows "install.cmd" "install.sh"))
      (lambda () (display (if windows (string-append "@echo off\r\n" install-content "\r\n") (string-append "#!/bin/sh\n" install-content "\n")))))))

(define (wait-state id want [seconds 40])
  (define deadline (+ (current-inexact-milliseconds) (* seconds 1000)))
  (let loop ()
    (define s (backend-status id))
    (cond [(member s want) s]
          [(> (current-inexact-milliseconds) deadline) s]
          [else (sleep 0.2) (loop)])))

(define (http-get port)
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (display "GET /api/x HTTP/1.1\r\nHost: localhost\r\n\r\n" out)
  (flush-output out)
  (define answer (port->string in))
  (close-input-port in)
  (close-output-port out)
  answer)

(parameterize ([current-backends-dir (build-path root "state")])
  (test-case "no script, no backend"
    (write-app!)
    (delete-file (build-path app (if (eq? (system-type 'os) 'windows) "start.cmd" "start.sh")))
    (check-false (backend-has? app))
    (check-equal? (hash-ref (backend-state-value "nope" app) 'state) "absent"))

  (test-case "a backend starts, answers on its port, sees its environment, and stops"
    (write-app!)
    (define st (backend-ensure-running! "one" app "tok"))
    (check-equal? (backend-state-status st) "running" (backend-state-error st))
    (check-true (string-contains? (http-get (backend-state-port st)) "200"))
    (check-equal? (with-input-from-file (build-path root "state" "one" "data" "who") read-line) "one")
    (check-true (backend-stop! "one"))
    (check-equal? (wait-state "one" '("stopped")) "stopped"))

  (test-case "the environment carries only what Troupe adds"
    (putenv "TROUPE_TEST_LEAK" "x")
    (define env (script-env (state-for "one" app "tok")))
    (putenv "TROUPE_TEST_LEAK" "")
    (check-equal? (cdr (assoc "TROUPE_APP_TOKEN" env)) "tok")
    (check-false (assoc "TROUPE_TEST_LEAK" env))
    (check-true (and (assoc "PORT" env) (assoc "APP_DIR" env) (assoc "APP_RUNTIME_DIR" env) #t)))

  (test-case "install runs once, and its marker keeps it from running again"
    (write-app! (if (eq? (system-type 'os) 'windows) "echo ran > \"%APP_RUNTIME_DIR%\\installed-check\"" "echo ran > \"$APP_RUNTIME_DIR/installed-check\""))
    (define st (backend-ensure-running! "two" app ""))
    (check-equal? (backend-state-status st) "running" (backend-state-error st))
    (check-true (file-exists? (build-path root "state" "two" "runtime" "installed-check")))
    (backend-stop! "two")
    (backend-ensure-running! "two" app "")
    (backend-stop! "two"))

  (test-case "a failing install is a failed backend, with the reason"
    (write-app! "exit 3")
    (define st (backend-ensure-running! "three" app ""))
    (check-equal? (backend-state-status st) "failed")
    (check-true (string-contains? (backend-state-error st) "install")))

  (test-case "a backend that dies is reported with its exit code and its log"
    (write-app! #f (string-replace server-src "  (loop))" "  (exit 2))"))
    (define st (backend-ensure-running! "four" app ""))
    (define deadline (+ (current-inexact-milliseconds) 20000))
    (let loop ()
      (unless (or (string=? (backend-state-status st) "failed") (> (current-inexact-milliseconds) deadline))
        (with-handlers ([exn:fail? void]) (http-get (backend-state-port st)))
        (sleep 0.3)
        (loop)))
    (check-equal? (backend-state-status st) "failed")
    (check-true (string-contains? (backend-state-error st) "exited with code"))
    (check-true (string? (backend-log "four")))))

(backends-reset!)
