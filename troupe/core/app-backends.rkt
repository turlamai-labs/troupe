#lang racket/base

;; A supervised backend process for an application, as Octopus has: an
;; app that ships an executable `start.sh` (or `start.cmd` on Windows)
;; at its root gets a port, a handful of environment variables and a
;; process Troupe watches. It never learns what Python or Node is —
;; `install.sh` (or `install.cmd`) does that, and the agent that wrote
;; the app wrote it.
;;
;; What lives here is the lifecycle: install once, lazy start,
;; readiness, idle stop, crash reporting, and the log tail that makes
;; a dead backend debuggable. Routing lives in app-server.rkt.

(require racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         racket/sequence
         racket/system
         racket/tcp
         (only-in "history.rkt" current-history-dir))

(provide (struct-out backend-state)
         backend-states
         current-app-server-origin
         current-backends-dir
         backend-script
         install-script
         backend-has?
         backend-state-value
         script-env
         make-env
         spawn-script!
         state-for
         backend-status
         backend-port
         backend-log
         backend-ensure-running!
         backend-stop!
         backend-stop-all!
         app-token!
         backends-reset!
         port-free?
         free-port)

(define backend-states '("absent" "installing" "stopped" "starting" "running" "failed"))

;; How long a backend may take to bind its port before it is called broken.
(define ready-timeout-s 30.0)
;; Dependency installs pull from the network; give them room, not forever.
(define install-timeout-s 600.0)
;; Idle backends are stopped; the next request starts one again.
(define idle-timeout-s (* 15 60))
(define reap-interval-s 60.0)
;; Hard cap on concurrently running backends, least recently used stopped first.
(define max-running 4)
(define log-tail-lines 200)

;; The loopback server the app's own pages and tools are served through
;; (app-server.rkt), as a backend sees it: "http://127.0.0.1:<port>", or
;; #f when it is not running.
(define current-app-server-origin (make-parameter #f))

;; Where an app's backend state lives: a parameter so tests can move it.
(define current-backends-dir
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "apps")))

(struct backend-state (id dir port token proc [status #:mutable] [error #:mutable] [used #:mutable] [log #:mutable] [thread #:mutable]) #:transparent)

(define states (make-hash))
(define states-lock (make-semaphore 1))

(define (backend-reset-all!)
  (hash-clear! states))

(define (backends-reset!)
  (backend-stop-all!)
  (backend-reset-all!))

;; ---------- scripts ------------------------------------------------------------------------

(define (backend-script dir)
  (for/first ([name (in-list (if (eq? (system-type 'os) 'windows)
                                (list "start.cmd" "start.bat" "start.sh")
                                (list "start.sh")))]
             #:when (file-exists? (build-path dir name)))
    name))

(define (install-script dir)
  (for/first ([name (in-list (if (eq? (system-type 'os) 'windows)
                                (list "install.cmd" "install.bat" "install.sh")
                                (list "install.sh")))]
             #:when (file-exists? (build-path dir name)))
    name))

(define (backend-has? dir)
  (and dir (directory-exists? dir) (backend-script dir) #t))

;; ---------- ports ---------------------------------------------------------------------------

(define (port-free? port)
  (with-handlers ([exn:fail:network? (lambda (_) #f)])
    (define l (tcp-listen port 4 #t "127.0.0.1"))
    (tcp-close l)
    #t))

;; A port nobody is listening on. Small race, as every such picker has;
;; a backend that loses it fails to start and is started again.
(define (free-port)
  (define l (tcp-listen 0 4 #t "127.0.0.1"))
  (define-values (_host port _ip _zero) (tcp-addresses l #t))
  (tcp-close l)
  port)

(define (port-accepts? port)
  (with-handlers ([exn:fail:network? (lambda (_) #f)])
    (define-values (in out) (tcp-connect "127.0.0.1" port))
    (close-input-port in)
    (close-output-port out)
    #t))

;; ---------- state --------------------------------------------------------------------------

(define (state-for id dir [token ""])
  (call-with-semaphore
   states-lock
   (lambda ()
     (or (hash-ref states id #f)
         (let ([st (backend-state id dir (free-port) token #f "absent" "" (current-seconds) '() #f)])
           (hash-set! states id st)
           st)))))

(define (backend-status id) (backend-state-status (state-for id "")))
(define (backend-port id) (backend-state-port (state-for id "")))
(define (backend-log id) (string-join (reverse (backend-state-log (state-for id ""))) "\n"))

;; The token a backend shows when it calls back into Troupe, scoped to
;; one app. Kept in a file so a backend that keeps running finds the
;; same one after Troupe restarts.
(define (app-token! id)
  (define p (build-path (current-backends-dir) id "token"))
  (define (fresh)
    (define tok (string-append* (for/list ([_ 6]) (number->string (random (expt 2 28)) 16))))
    (make-directory* (or (path-only p) "."))
    (with-output-to-file p #:exists 'replace (lambda () (displayln tok)))
    tok)
  (or (with-handlers ([exn:fail? (lambda (_) #f)])
        (and (file-exists? p) (string-trim (file->string p))))
      (with-handlers ([exn:fail? (lambda (_) (number->string (random (expt 2 28)) 16))]) (fresh))))

(define (set-status! st status [error ""])
  (set-backend-state-status! st status)
  (set-backend-state-error! st error)
  (set-backend-state-used! st (current-seconds)))

;; What the page and the operation table see.
(define (backend-state-value id [dir #f])
  (define st (hash-ref states id #f))
  (hash 'id id
        'state (if st (backend-state-status st) (if (and dir (backend-has? dir)) "stopped" "absent"))
        'port (and st (backend-state-port st))
        'error (and st (backend-state-error st))
        'log (and st (string-join (reverse (backend-state-log st)) "\n"))))

;; ---------- the environment ----------------------------------------------------------------

;; What Troupe adds to a backend script's environment. The script runs
;; over a minimal base — PATH, HOME and a few platform variables —
;; never the whole environment of the desktop app, which holds engine
;; logins and connector settings; a backend has no business seeing any
;; of it.
(define (minimal-env)
  (for/list ([name (in-list '("PATH" "HOME" "USERPROFILE" "LANG" "LC_ALL" "TEMP" "TMP" "SYSTEMROOT" "SYSTEMDRIVE" "COMSPEC" "APPDATA" "LOCALAPPDATA"))]
            #:do [(define v (getenv name))]
            #:when v)
    (cons name v)))

(define (script-env st)
  (define id (backend-state-id st))
  (define dir (backend-state-dir st))
  (define data (build-path (current-backends-dir) id "data"))
  (define runtime (build-path (current-backends-dir) id "runtime"))
  (make-directory* data)
  (make-directory* runtime)
  (append (minimal-env)
          (list (cons "APP_ID" id)
                (cons "APP_DIR" (path->string dir))
                (cons "APP_DATA_DIR" (path->string data))
                (cons "APP_RUNTIME_DIR" (path->string runtime))
                (cons "PORT" (number->string (backend-state-port st)))
                ;; How a backend calls its agents and tells its person, through
                ;; the loopback server; the token is scoped to this one app.
                (cons "TROUPE_APP_TOKEN" (backend-state-token st))
                (cons "TROUPE_AGENT_API" (format "~a/apps/~a/agent" (or (current-app-server-origin) "") id))
                (cons "TROUPE_NOTIFY_API" (format "~a/apps/~a/notify" (or (current-app-server-origin) "") id)))))

;; ---------- running a script ----------------------------------------------------------------

(define (append-log! st line)
  (define log (cons line (backend-state-log st)))
  (set-backend-state-log! st (take log (min (length log) log-tail-lines)))
  (define p (build-path (current-backends-dir) (backend-state-id st) "runtime" "backend.log"))
  (with-handlers ([exn:fail? void])
    (let ([port (open-output-file p #:exists 'append)])
      (display line port)
      (newline port)
      (close-output-port port))))

;; An environment made of only the pairs given, nothing inherited.
(define (make-env vars)
  (apply make-environment-variables
         (append* (for/list ([pair (in-list vars)])
                    (list (string->bytes/utf-8 (car pair)) (string->bytes/utf-8 (cdr pair)))))))

;; Starts a script of the app's directory with the given environment.
(define (spawn-script! full env)
  (define windows (eq? (system-type 'os) 'windows))
  (parameterize ([current-environment-variables env])
    (cond [(and windows (regexp-match? #rx"(?i:[.](cmd|bat))$" (path->string full)))
           (subprocess #f #f #f (or (getenv "COMSPEC") "cmd") "/c" (path->string full))]
          [(and windows (regexp-match? #rx"[.]sh$" (path->string full)))
           (define bash (find-executable-path "bash" #f))
           (unless bash (error 'backend "no bash on the PATH to run ~a" full))
           (subprocess #f #f #f bash (path->string full))]
          ;; A script an agent wrote is rarely marked executable, so it
          ;; runs through the shell instead of on its own.
          [else (subprocess #f #f #f "/bin/sh" (path->string full))])))

;; Whether a process has ended (its status is the exit code then).
(define (process-ended? proc)
  (not (eq? (subprocess-status proc) 'running)))

;; Reads a process's output into the log until it closes.
(define (pump-logs! st in err)
  (define (pump p)
    (when p
      (let loop ()
        (define line (read-line p))
        (unless (eof-object? line) (append-log! st line) (loop)))))
  (thread (lambda () (pump in)))
  (thread (lambda () (pump err))))

;; Runs a script and waits for it to end, logging its output. Returns
;; the exit code, or 'timeout.
(define (run-script! st script [timeout install-timeout-s] [env (make-env (script-env st))])
  (define-values (proc in out err) (spawn-script! (build-path (backend-state-dir st) script) env))
  (close-output-port out)
  (define reader (thread (lambda ()
                           (define (pump p)
                             (let loop ()
                               (define line (read-line p))
                               (unless (eof-object? line) (append-log! st line) (loop))))
                           (pump in)
                           (pump err))))
  (define start (current-inexact-milliseconds))
  (define code
    (let loop ()
      (cond [(process-ended? proc) (subprocess-wait proc) (subprocess-status proc)]
            [(> (/ (- (current-inexact-milliseconds) start) 1000.0) timeout)
             (kill-group! proc)
             (subprocess-wait proc)
             'timeout]
            [else (sleep 0.1) (loop)])))
  (kill-group! proc)
  (thread-wait reader)
  code)

;; A backend is one process tree; the script's children go with it. On
;; Windows that is taskkill's job; should the tree somehow outlive it,
;; the process itself is still killed, so a watcher never waits on a
;; process it has asked to end.
(define (kill-group! proc)
  (when (eq? (system-type 'os) 'windows)
    (with-handlers ([exn:fail? void])
      (define taskkill (build-path (or (getenv "SYSTEMROOT") "C:\\Windows") "System32" "taskkill.exe"))
      (define-values (p _i _o _e) (subprocess #f #f #f taskkill "/PID" (number->string (subprocess-pid proc)) "/T" "/F"))
      (subprocess-wait p)))
  (unless (process-ended? proc)
    (with-handlers ([exn:fail? void]) (subprocess-kill proc #t))
    (with-handlers ([exn:fail? void]) (subprocess-kill proc #f))))

;; ---------- lifecycle -----------------------------------------------------------------------

;; Makes sure the app's dependencies are installed once. Returns 'ok,
;; 'failed or 'timeout.
(define (install! st)
  (define runtime (build-path (current-backends-dir) (backend-state-id st) "runtime"))
  (define marker (build-path runtime "installed"))
  (define script (and (backend-state-dir st) (install-script (backend-state-dir st))))
  (cond [(or (file-exists? marker) (not script)) 'ok]
        [else
         (make-directory* runtime)
         (set-status! st "installing")
         (define code (run-script! st script install-timeout-s))
         (cond [(eq? code 0) (with-output-to-file marker (lambda () (display (current-seconds)))) 'ok]
               [else (set-status! st "failed" (format "install ~a ended with ~a" script code)) 'failed])]))

;; Starts the backend in a thread of its own: install, run, wait for
;; the port, watch the process. Returns the state at once.
(define (backend-start! id dir [token ""])
  (define st (state-for id dir token))
  (cond [(member (backend-state-status st) '("installing" "starting" "running")) st]
        [(not (backend-has? dir)) (set-status! st "absent" "no start script") st]
        [else
         (evict-idle! st)
         (set-status! st "starting")
         (set-backend-state-thread! st
                                    (thread (lambda () (run-backend! st))))
         st]))

(define (run-backend! st)
  (cond [(not (eq? (install! st) 'ok)) (void)]
        [else
         (define script (backend-script (backend-state-dir st)))
         (define-values (proc in out err) (spawn-script! (build-path (backend-state-dir st) script) (make-env (script-env st))))
         (close-output-port out)
         (pump-logs! st in err)
         (if (not (wait-ready st))
             (begin (kill-group! proc) (subprocess-wait proc)
                    (set-status! st "failed" (format "no answer on port ~a in ~a s" (backend-state-port st) ready-timeout-s)))
             (let loop ()
               (cond [(process-ended? proc)
                      (subprocess-wait proc)
                      (define code (subprocess-status proc))
                      (kill-group! proc)
                      (set-status! st (if (eq? code 0) "stopped" "failed")
                                 (if (eq? code 0) "" (format "~a exited with code ~a" script code)))]
                     [(> (- (current-seconds) (backend-state-used st)) (inexact->exact (floor idle-timeout-s)))
                      (kill-group! proc) (subprocess-wait proc) (set-status! st "stopped")]
                     [else (sleep 1) (loop)])))]))

(define (wait-ready st)
  (define deadline (+ (current-inexact-milliseconds) (* ready-timeout-s 1000.0)))
  (let loop ()
    (cond [(port-accepts? (backend-state-port st)) (set-status! st "running") #t]
          [(> (current-inexact-milliseconds) deadline) #f]
          [else (sleep 0.25) (loop)])))

;; Stops the least recently used backend when the cap is reached.
(define (evict-idle! st)
  (define running
    (for/list ([other (in-hash-values states)]
               #:when (and (not (eq? other st)) (member (backend-state-status other) '("running" "starting"))))
      other))
  (define extra (- (length running) (- max-running 1)))
  (for ([other (in-list (take (sort running (lambda (a b) (< (backend-state-used a) (backend-state-used b)))) (max 0 extra)))])
    (backend-stop! (backend-state-id other))))

;; Stops a backend: its watcher sees the idle time and kills the tree.
;; Returns whether it is stopped (within a few seconds).
(define (backend-stop! id)
  (define st (hash-ref states id #f))
  (and st
       (let ([deadline (+ (current-inexact-milliseconds) 8000.0)])
         (set-backend-state-used! st 0)
         (let loop ()
           (cond [(not (member (backend-state-status st) '("running" "starting"))) #t]
                 [(> (current-inexact-milliseconds) deadline) #f]
                 [else (sleep 0.2) (loop)])))))

(define (backend-stop-all!)
  (for ([id (in-hash-keys states)]) (backend-stop! id)))

;; Starts the backend if it is not running and waits until it answers
;; (or fails to). The state after that.
(define (backend-ensure-running! id dir [token ""])
  (define st (backend-start! id dir (if (string=? token "") (app-token! id) token)))
  (define deadline (+ (current-inexact-milliseconds) (+ (* ready-timeout-s 1000.0) (* install-timeout-s 1000.0))))
  (let loop ()
    (cond [(string=? (backend-state-status st) "running") st]
          [(string=? (backend-state-status st) "failed") st]
          [(> (current-inexact-milliseconds) deadline) st]
          [else (sleep 0.2) (loop)])))
