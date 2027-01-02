#lang racket/base

;; Headless Troupe node: the same device-session client the desktop
;; signs in with, minus the window. It registers this machine against a
;; Troupe server, long-polls for turns, runs each over a local engine and
;; streams the events back (protocol: docs/NODE-PROTOCOL.md). Nothing in
;; this file's require chain loads a GUI module or a browser.
;;
;;   racket node.rkt [--server https://host] [--account name]
;;
;; Server and account come from the flags or TROUPE_SERVER/TROUPE_ACCOUNT;
;; the password comes from TROUPE_PASSWORD or a hidden TTY prompt. The
;; saved connection lives in client.json under the Troupe data root
;; (TROUPE_ROOT, else the platform preferences dir) — the same file and
;; keys the desktop client writes. The password is never logged.

(require racket/file
         racket/format
         racket/port
         racket/string
         racket/system
         (only-in "troupe/core/client-config.rkt"
                  client-config save-client!
                  client-server-root token-valid?)
         (only-in "troupe/core/node.rkt"
                  node-login! start-node! node-status node-stop!))

;; ---------- configuration ---------------------------------------------------------------------

(define (env-value k)
  (define v (getenv k))
  (and v (non-empty-string? (string-trim v)) (string-trim v)))

(define (saved-ref k)
  (define c (client-config))
  (and c (hash-ref c k #f)))

;; Device name for the headless node: short hostname only, domain
;; stripped. The platform word stays on the session's platform field,
;; not in the name.
(define (node-device-name)
  (define host-env (or (env-value "HOSTNAME") (env-value "COMPUTERNAME") ""))
  (define host
    (if (non-empty-string? host-env)
        host-env
        (with-handlers ([exn:fail? (lambda (_) "")])
          (string-trim
           (with-output-to-string (lambda () (system "hostname")))))))
  (define host-no-domain (if (string=? host "") "" (car (string-split host "."))))
  (if (non-empty-string? host-no-domain) host-no-domain "Troupe node"))

;; ---------- node handle -----------------------------------------------------------------------

(define current-handle (box #f))
(define last-state #f)

(define (log-line fmt . args)
  (apply fprintf (current-output-port) fmt args)
  (newline)
  (flush-output))

;; One log line per state change; the journal reads stdout.
(define (report-state state detail)
  (unless (eq? state last-state)
    (set! last-state state)
    (log-line "[~a] ~a" (symbol->string state) (or detail ""))))

(define (launch-node! server token [hint #f])
  (define dev (or (saved-ref 'device) (node-device-name)))
  (define h
    (start-node! #:server server
                 #:token token
                 #:name dev
                 #:node-id hint
                 #:on-register
                 (lambda (node-id)
                   (define c (client-config))
                   (when c (save-client! (hash-set c 'nodeId node-id))))
                 #:on-status report-state))
  (set-box! current-handle h)
  h)

;; Signs in, then saves the connection the same way the desktop does:
;; server, account, device name, session token and (kept across reconnects)
;; node id. The password never reaches the config file.
(define (login! server account password)
  (define root (client-server-root server))
  (define token (node-login! root account password))
  (define dev (node-device-name))
  (define before (client-config))
  (define node-id
    (and before
         (equal? (hash-ref before 'server #f) root)
         (equal? (hash-ref before 'name #f) account)
         (hash-ref before 'nodeId #f)))
  (save-client!
   (make-hasheq
    (filter values
            (list (cons 'server root)
                  (cons 'name account)
                  (cons 'device dev)
                  (cons 'token token)
                  (and node-id (cons 'nodeId node-id))))))
  token)

;; ---------- credential prompts ----------------------------------------------------------------

(define (open-tty)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (or (and (terminal-port? (current-input-port)) (current-input-port))
        (open-input-file "/dev/tty"))))

(define (read-hidden prompt)
  (define in (open-tty))
  (unless in (error 'node "no terminal: set TROUPE_PASSWORD instead"))
  (define unix? (memq (system-type 'os) '(unix macos)))
  (when unix? (system "stty -echo </dev/tty >/dev/tty 2>/dev/null || true"))
  (dynamic-wind
    void
    (lambda ()
      (display prompt)
      (flush-output)
      (define v (read-line in))
      (newline)
      v)
    (lambda ()
      (when unix? (system "stty echo </dev/tty >/dev/tty 2>/dev/null || true")))))

;; ---------- supervisor -------------------------------------------------------------------------

;; Starts the node from the saved session when its token still opens the
;; account. Answers #t when a handle is running.
(define (try-saved-node)
  (define c (client-config))
  (define token (and c (hash-ref c 'token #f)))
  (and token
       (non-empty-string? token)
       (token-valid? (hash-ref c 'server "") token)
       (begin
         (launch-node! (hash-ref c 'server "") token (hash-ref c 'nodeId #f))
         #t)))

(define (relogin-with-env!)
  (define server (or (env-value "TROUPE_SERVER") (saved-ref 'server)))
  (define account (or (env-value "TROUPE_ACCOUNT") (saved-ref 'name)))
  (define token (login! server account (env-value "TROUPE_PASSWORD")))
  (void (launch-node! server token (saved-ref 'nodeId))))

;; The session was signed out (or the server forgot it twice). Drop the
;; dead token; with an env password we can sign back on our own, otherwise
;; stay alive under systemd and wait for the operator to sign in again.
(define (handle-unauthorized!)
  (eprintf "[unauthorized] the session was signed out; sign in again~n")
  (flush-output)
  (define c (client-config))
  (when c (save-client! (hash-remove c 'token)))
  (if (env-value "TROUPE_PASSWORD")
      (with-handlers ([exn:fail? (lambda (e)
                                   (eprintf "[login] ~a~n" (exn-message e))
                                   (wait-for-credentials))])
        (sleep 5)
        (relogin-with-env!))
      (wait-for-credentials)))

;; No usable credentials: keep the process up (systemd shows active) and
;; re-check the saved config in case the operator signs in out of band.
(define (wait-for-credentials)
  (eprintf "[waiting for credentials] provide TROUPE_SERVER/TROUPE_ACCOUNT/TROUPE_PASSWORD or rerun the installer~n")
  (flush-output)
  (let loop ()
    (sleep 60)
    (unless (unbox current-handle)
      (with-handlers ([exn:fail? (lambda (e) (eprintf "[login] ~a~n" (exn-message e)))])
        (try-saved-node)))
    (loop)))

(define (supervise)
  (let loop ()
    (sleep 5)
    (define h (unbox current-handle))
    (when h
      (define s (node-status h))
      (when (eq? (car s) 'unauthorized)
        (node-stop! h)
        (set-box! current-handle #f)
        (handle-unauthorized!)))
    (loop)))

;; ---------- entry ------------------------------------------------------------------------------

(define (parse-args argv)
  (let loop ([args argv] [server #f] [account #f])
    (cond
      [(null? args) (values server account)]
      [(and (>= (length args) 2) (string=? (car args) "--server"))
       (loop (cddr args) (cadr args) account)]
      [(and (>= (length args) 2) (string=? (car args) "--account"))
       (loop (cddr args) server (cadr args))]
      [else (loop (cdr args) server account)])))

(module+ main
  (define-values (arg-server arg-account)
    (parse-args (vector->list (current-command-line-arguments))))
  (define pw (env-value "TROUPE_PASSWORD"))

  ;; Try the saved session first: the desktop and this node share client.json.
  (define started? (try-saved-node))

  (unless started?
    (define saved (client-config))
    (define server (or arg-server (env-value "TROUPE_SERVER")
                        (and saved (hash-ref saved 'server #f))))
    (define account (or arg-account (env-value "TROUPE_ACCOUNT")
                        (and saved (hash-ref saved 'name #f))))
    (with-handlers ([exn:fail? (lambda (e)
                                  (eprintf "[login] ~a~n" (exn-message e))
                                  (wait-for-credentials))])
      (unless (and server (non-empty-string? (string-trim server)))
        (error 'node "no server address: pass --server or TROUPE_SERVER"))
      (unless (and account (non-empty-string? (string-trim account)))
        (error 'node "no account name: pass --account or TROUPE_ACCOUNT"))
      (define password (or pw (read-hidden "Password: ")))
      (define token (login! server account password))
      (void (launch-node! server token (saved-ref 'nodeId)))))

  (supervise))
