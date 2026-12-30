#lang racket/base

;; Accounts: one installation serves one owner alone (a single default
;; account that nobody signs in to) or several people side by side, each
;; with their own roster, conversations, apps, settings and memory.
;;
;; The layout under the installation directory (pref-dir/Troupe):
;;
;;   accounts.json              the registry: id, name, role, password hash
;;   sessions.json              open sessions (token hashes), installation-wide
;;   accounts/<id>/agents.json  everything an account owns
;;   accounts/<id>/work/…       one directory per conversation
;;   accounts/<id>/agents/<agent-id>/memory|skills
;;   accounts/<id>/apps.json, apps/, schedules.json, settings.json,
;;                 connectors.json, audit.jsonl, delivery.json
;;
;; engines.json and environment.json stay at the root: they describe this
;; machine, not a person. The Core never looks at a password; the HTTP
;; layer resolves a request's session to an account id and runs the
;; handlers under (with-account id …).

(require crypto
         (only-in crypto/libcrypto libcrypto-factory)
         (only-in file/sha1 hex-string->bytes)
         json
         racket/file
         racket/list
         racket/string
         racket/port
         racket/random
         (prefix-in id: "account-id.rkt")
         (prefix-in agents: "agents.rkt")
         (only-in "app-backends.rkt" current-backends-dir)
         (only-in "apps.rkt" current-apps-file)
         (only-in "audit.rkt" audit-file)
         (only-in "connectors.rkt" current-connectors-file)
         (only-in "chat.rkt" current-workspace)
         (only-in "delivery.rkt" delivery-file)
         (only-in "history.rkt" current-history-dir)
         (only-in "memory.rkt" current-agents-dir)
         (only-in "schedules.rkt" current-schedules-file)
         (only-in "settings.rkt" current-settings-file))

;; The digest factory is pinned to libcrypto (as the updater does): the
;; default factory loads gmp, which is not on every host.
(crypto-factories (list libcrypto-factory))

(provide troupe-root
         (rename-out [id:default-account default-account]
                  [id:current-account current-account]
                  [id:account-from-environment account-from-environment])
         account-dir
         account-exists?
         account-ids
         with-account
         call-with-account
         migrate-legacy-layout!
         ;; registry
         accounts-load
         accounts-save!
         account-record
         account-count
         account-create!
         account-set-password!
         account-remove!
         account-expires
         account-set-expiry!
         account-expired?
         account-default-node
         account-set-default-node!
         password-hash
         password-matches?
         sessions-close-account!
         ;; sessions
         session-open!
         session-account
         session-touch!
         sessions-of-account
         session-close-by-id!
         session-close!
         session-lifetime
         session-cookie-name
         session-prefix
         account-snapshot
         restore-snapshot)

;; Account ids are lowercase letters, digits and dashes, up to 41 characters.
(define (valid-account-id? id)
  (and (string? id)
       (<= 1 (string-length id) 41)
       (regexp-match? #rx"^[a-z0-9][a-z0-9-]*$" id)
       #t))
(define (path-exists? p)
  (or (file-exists? p) (directory-exists? p)))

;; The installation root: the platform configuration directory by default,
;; or the directory TROUPE_ROOT names. A server run by a service manager
;; has no "configuration directory" of its own, so its unit sets the
;; variable and the data stays under the state directory systemd gives it.
(define (default-root)
  (define given (getenv "TROUPE_ROOT"))
  (if (and given (positive? (string-length given)))
      (string->path given)
      (build-path (find-system-path 'pref-dir) "Troupe")))

(define troupe-root (make-parameter (default-root)))

;; The account a single-owner installation uses without signing in.

(define (accounts-file) (build-path (troupe-root) "accounts.json"))
(define (sessions-file) (build-path (troupe-root) "sessions.json"))
(define (sessions-dir) (build-path (troupe-root) "accounts"))

(define (account-dir [id (id:current-account)])
  (build-path (sessions-dir) id))

(define (account-exists? id)
  (and (string? id) (valid-account-id? id)
       (directory-exists? (account-dir id))))

;; The accounts that have a directory, whether or not the registry lists
;; them (the registry lists the ones with a password).
(define (account-ids)
  (if (directory-exists? (sessions-dir))
      (sort (filter (lambda (p) (directory-exists? (build-path (sessions-dir) p)))
                    (map path->string (directory-list (sessions-dir))))
            string<?)
      '()))

;; Every file the Core reads or writes for one account. A new per-account
;; file is added here, nowhere else.
(define (account-files id)
  (define dir (account-dir id))
  (list (cons agents:current-agents-file (build-path dir "agents.json"))
        (cons current-backends-dir (build-path dir "apps"))
        (cons current-apps-file (build-path dir "apps.json"))
        (cons audit-file (build-path dir "audit.jsonl"))
        (cons current-connectors-file (build-path dir "connectors.json"))
        (cons current-workspace (build-path dir "work"))
        (cons delivery-file (build-path dir "delivery.json"))
        (cons current-history-dir (build-path dir "work"))
        (cons current-agents-dir (build-path dir "agents"))
        (cons current-schedules-file (build-path dir "schedules.json"))
        (cons current-settings-file (build-path dir "settings.json"))))


(define (with-account id thunk)
  ;; The account's directory exists before any of its files is written.
  (make-directory* (account-dir id))
  (parameterize ([id:current-account id]
                 [agents:current-agents-file (build-path (account-dir id) "agents.json")]
                 [current-backends-dir (build-path (account-dir id) "apps")]
                 [current-apps-file (build-path (account-dir id) "apps.json")]
                 [audit-file (build-path (account-dir id) "audit.jsonl")]
                 [current-connectors-file (build-path (account-dir id) "connectors.json")]
                 [current-workspace (build-path (account-dir id) "work")]
                 [delivery-file (build-path (account-dir id) "delivery.json")]
                 [current-history-dir (build-path (account-dir id) "work")]
                 [current-agents-dir (build-path (account-dir id) "agents")]
                 [current-schedules-file (build-path (account-dir id) "schedules.json")]
                 [current-settings-file (build-path (account-dir id) "settings.json")])
    (thunk)))

(define (call-with-account id thunk) (with-account id thunk))

;; Snapshot the account-scoped parameters. A streaming response writes its
;; body after the request wrapper's dynamic extent has exited, so the writer
;; thread restores these from the snapshot instead of the installation
;; defaults.
(define (account-snapshot id)
  (for/list ([p (in-list (account-files id))])
    (cons (car p) ((car p)))))

(define (restore-snapshot snapshot thunk)
  (define saved
    (for/list ([p (in-list snapshot)])
      (cons (car p) ((car p)))))
  (for ([p (in-list snapshot)])
    ((car p) (cdr p)))
  (dynamic-wind void thunk
                (lambda ()
                  (for ([p (in-list saved)])
                    ((car p) (cdr p))))))

(define (root-file name) (build-path (troupe-root) name))

;; Before accounts, everything an account owns lay at the root. The first
;; start with accounts moves it into the default account; a file already
;; in the account's directory wins over the root one. Returns the names
;; moved.
(define (migrate-legacy-layout!)
  (define moved '())
  (define (legacy-names)
    '("agents.json" "members.json" "work" "agents" "apps.json" "apps" "schedules.json"
      "settings.json" "connectors.json" "audit.jsonl" "delivery.json"))
  (when (directory-exists? (troupe-root))
    (define target (account-dir id:default-account))
    (for ([name (in-list (legacy-names))]
          #:when (and (path-exists? (root-file name))
                      (not (path-exists? (build-path target name)))))
      (make-directory* target)
      (rename-file-or-directory (root-file name) (build-path target name) #t)
      (set! moved (cons name moved))))
  moved)

;; ---------- registry -------------------------------------------------------------

(define (read-registry)
  (and (file-exists? (accounts-file))
       (with-handlers ([exn:fail? (lambda (_) '())])
         (define j (string->jsexpr (file->string (accounts-file))))
         (if (hash? j) (hash-ref j 'accounts '()) '()))))

(define (accounts-load) (or (read-registry) '()))

(define (accounts-save! accounts)
  (make-directory* (troupe-root))
  (define tmp (path-add-extension (accounts-file) ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (hasheq 'accounts accounts)))))
  (rename-file-or-directory tmp (accounts-file) #t))

(define (account-record id)
  (for/first ([a (in-list (accounts-load))] #:when (equal? (hash-ref a 'id #f) id)) a))

(define (account-count) (length (accounts-load)))

;; A new account: the first one is the admin (the person who claimed this
;; installation); the others are members an admin invites. The id is made
;; from the name and made unique; an installation's first owner takes the
;; default directory (`#:id`), so the data the desktop already has stays
;; the owner's.
(define (account-create! name password [role #f] #:id [given-id #f])
  (define accounts (accounts-load))
  (define base (string-trim (regexp-replace* #rx"[^a-z0-9]+" (string-downcase (string-trim name)) "-") #rx"-"))
  (define base* (if (string=? base "") "account" base))
  (define id (or given-id
                 (let loop ([candidate base*] [n 1])
                   (if (or (account-exists? candidate) (assoc-account candidate accounts))
                       (loop (format "~a-~a" base* (add1 n)) (add1 n))
                       candidate))))
  (define actual-role (or role (if (null? accounts) "admin" "member")))
  (unless (valid-account-id? id)
    (raise-argument-error 'account-create! "account id" id))
  (define record (hasheq 'id id 'name (string-trim name) 'role actual-role
                         'password (password-hash password)
                         'created (current-seconds)))
  (accounts-save! (append accounts (list record)))
  (make-directory* (account-dir id))
  record)

(define (assoc-account id accounts)
  (for/first ([a (in-list accounts)] #:when (equal? (hash-ref a 'id #f) id)) a))

(define (account-update! id f)
  (define accounts (accounts-load))
  (define a (assoc-account id accounts))
  (and a (let ([updated (f a)])
           (accounts-save! (map (lambda (x) (if (equal? (hash-ref x 'id #f) id) updated x)) accounts))
           updated)))

(define (account-set-password! id password)
  (account-update! id (lambda (a) (hash-set a 'password (password-hash password)))))

(define (account-remove! id)
  (accounts-save! (filter (lambda (a) (not (equal? (hash-ref a 'id #f) id))) (accounts-load))))

;; The account's validity deadline (epoch seconds), or #f when it does
;; not expire.
(define (account-expires id)
  (define a (account-record id))
  (and a (hash-ref a 'expires #f)))

(define (account-set-expiry! id expires)
  (account-update! id (lambda (a)
                        (if expires (hash-set a 'expires expires) (hash-remove a 'expires)))))

;; The account's default node for new agents: "auto" (pick an online
;; node at claim time) or a node id. Stored on the account record.
(define (account-default-node account)
  (define a (account-record account))
  (and a (or (hash-ref a 'defaultNode #f) "auto")))

(define (account-set-default-node! account value)
  (account-update! account (lambda (a) (hash-set a 'defaultNode value))))

;; Whether the account's validity has passed. An account without an
;; expiry never expires; `now` is an optional argument so tests do not
;; sleep.
(define (account-expired? id [now (current-seconds)])
  (define e (account-expires id))
  (and e (> now e)))

;; ---------- passwords -------------------------------------------------------------

;; scrypt (libcrypto), N = 2^14, r = 8, p = 1; the parameters travel
;; with the hash so they can be raised later. Random bytes come from the
;; operating system.
(define scrypt-n 16384)

(define (password-hash password)
  (define salt (crypto-random-bytes 16))
  (define key (scrypt (string->bytes/utf-8 password) salt #:N scrypt-n))
  (string-append "scrypt$" (number->string scrypt-n) "$"
                 (bytes->hex-string salt) "$" (bytes->hex-string key)))

(define (password-matches? password stored)
  (define parts (string-split stored "$"))
  (and (= (length parts) 4)
       (string=? (first parts) "scrypt")
       (let* ([n (string->number (second parts))]
              [salt (hex-string->bytes (third parts))]
              [expected (fourth parts)])
         (and n
              (string=? (bytes->hex-string (scrypt (string->bytes/utf-8 password) salt #:N n))
                        expected)))))
;; ---------- sessions -------------------------------------------------------------

(define session-cookie-name "troupe_session")
(define session-lifetime (* 30 24 60 60))
;; How often a session's "last used" is written down: every request
;; would be a file write for a field that only needs minute precision.
(define session-touch-interval 60)

(define sessions-lock (make-semaphore 1))
(define sessions-box (box #f))

(define (load-sessions)
  (when (not (unbox sessions-box))
    (set-box! sessions-box
              (if (file-exists? (sessions-file))
                  (with-handlers ([exn:fail? (lambda (_) '())])
                    (define j (string->jsexpr (file->string (sessions-file))))
                    (if (hash? j) (hash-ref j 'sessions '()) '()))
                  '())))
  (unbox sessions-box))

(define (save-sessions!)
  (make-directory* (troupe-root))
  (define tmp (path-add-extension (sessions-file) ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (hasheq 'sessions (unbox sessions-box))))))
  (rename-file-or-directory tmp (sessions-file) #t))

;; Opens a session for an account that gave the right password. The token
;; is returned once; only its hash is stored. `device` is the name the
;; transport read from the request ("Edge on Windows"); it is what the
;; Devices page shows next to the session.
;; Raw tokens live only in memory; the account file keeps the hash, so a
;; stolen file cannot replay a session. The map is rebuilt after a
;; restart: a reused record then mints a fresh token and rewrites its hash.
(define live-tokens (make-hash))

(define (session-open! name password [device "unknown"])
  (define a (ormap (lambda (rec)
                     (and (equal? (string-trim (hash-ref rec 'name "")) (string-trim name))
                          (password-matches? password (hash-ref rec 'password ""))
                          rec))
                   (accounts-load)))
  (and a
       (call-with-semaphore
        sessions-lock
        (lambda ()
          (load-sessions)
          (set-box! sessions-box (filter live-session? (unbox sessions-box)))
          (define account-id (hash-ref a 'id))
          ;; One session per device: a second sign-in from the same device
          ;; string refreshes the existing session instead of adding a new
          ;; one. The node UA device string stays separate from browsers.
          (define existing
            (for/or ([s (in-list (unbox sessions-box))]
                     #:when (and (equal? (hash-ref s 'account #f) account-id)
                                 (equal? (hash-ref s 'device "unknown") device)))
              s))
          (define token
            (if existing
                (let* ([now (current-seconds)]
                       [hash (hash-ref existing 'token "")]
                       [stored (hash-ref live-tokens hash #f)])
                  (if stored
                      (begin
                        (set-box! sessions-box
                                  (map (lambda (x) (if (string=? (hash-ref x 'token "") hash)
                                                       (hash-set* x 'last now 'expires (+ now session-lifetime))
                                                       x))
                                       (unbox sessions-box)))
                        stored)
                      (let ([token (bytes->hex-string (crypto-random-bytes 32))])
                        (hash-set! live-tokens (session-token-hash token) token)
                        (set-box! sessions-box
                                  (map (lambda (x) (if (string=? (hash-ref x 'token "") hash)
                                                       (hash-set* x 'token (session-token-hash token)
                                                                  'last now 'expires (+ now session-lifetime))
                                                       x))
                                       (unbox sessions-box)))
                        token)))
                (let ([token (bytes->hex-string (crypto-random-bytes 32))])
                  (hash-set! live-tokens (session-token-hash token) token)
                  (set-box! sessions-box
                            (cons (hasheq 'token (session-token-hash token)
                                          'account account-id
                                          'device device
                                          'last (current-seconds)
                                          'expires (+ (current-seconds) session-lifetime))
                                  (unbox sessions-box)))
                  token)))
          (save-sessions!)
          token))))

(define (live-session? s)
  (> (hash-ref s 'expires 0) (current-seconds)))

(define (session-token-hash token)
  (bytes->hex-string (digest 'sha256 (string->bytes/utf-8 token))))

;; The session record a token opens, or #f.
(define (session-record token)
  (and (string? token) (> (string-length token) 0)
       (let ([h (session-token-hash token)])
         (for/first ([s (in-list (load-sessions))]
                     #:when (and (string=? (hash-ref s 'token "") h)
                                 (> (hash-ref s 'expires 0) (current-seconds))))
           s))))

;; The account a token opens, or #f.
(define (session-account token)
  (define s (session-record token))
  (and s (hash-ref s 'account #f)))

;; Notes that a session was used, at most once per interval.
(define (session-touch! token)
  (define s (session-record token))
  (when (and s (> (- (current-seconds) (hash-ref s 'last 0)) session-touch-interval))
    (define h (hash-ref s 'token))
    (call-with-semaphore
     sessions-lock
     (lambda ()
       (set-box! sessions-box (map (lambda (x) (if (string=? (hash-ref x 'token "") h)
                                                   (hash-set x 'last (current-seconds))
                                                   x))
                                   (unbox sessions-box)))
       (save-sessions!)))))

;; The open sessions of an account for the Devices page: the hash prefix
;; stands in for the token, which never leaves this module. `current` is
;; the token of the asking session, marked so the page can tell it apart.
(define (sessions-of-account account [current #f])
  (for/list ([s (in-list (load-sessions))]
             #:when (and (equal? (hash-ref s 'account #f) account) (live-session? s)))
    (hasheq 'id (substring (hash-ref s 'token "") 0 12)
            'device (hash-ref s 'device "unknown")
            'last (hash-ref s 'last 0)
            'expires (hash-ref s 'expires 0)
            'current (and current (string=? (hash-ref s 'token "") (session-token-hash current)) #t))))

;; Ends one session of an account by the id the Devices page shows. The
;; account is checked so one account cannot end another's sessions.
(define (session-close-by-id! account id)
  (define prefix (if (and (string? id) (>= (string-length id) 8)) (substring id 0 12) #f))
  (and prefix
       (call-with-semaphore
        sessions-lock
        (lambda ()
          (load-sessions)
          (define mine (filter (lambda (s) (and (equal? (hash-ref s 'account #f) account)
                                                (string-prefix? (hash-ref s 'token "") prefix)))
                               (unbox sessions-box)))
          (for ([s (in-list mine)]) (hash-remove! live-tokens (hash-ref s 'token "")))
          (set-box! sessions-box (filter (lambda (s) (not (member s mine))) (unbox sessions-box)))
          (save-sessions!)
          (pair? mine)))))

;; The short session id a record shows on the Devices page: the hash
;; prefix, never the token itself. #f when the session is gone.
(define (session-prefix token)
  (define s (session-record token))
  (and s (substring (hash-ref s 'token "") 0 12)))

(define (session-close! token)
  (define h (session-token-hash token))
  (hash-remove! live-tokens h)
  (call-with-semaphore
   sessions-lock
   (lambda ()
     (load-sessions)
     (set-box! sessions-box (filter (lambda (s) (not (string=? (hash-ref s 'token "") h))) (unbox sessions-box)))
     (save-sessions!))))

;; Ends every session of an account (after a password change or removal).
(define (sessions-close-account! id)
  (call-with-semaphore
   sessions-lock
   (lambda ()
     (load-sessions)
     (define kept (filter (lambda (s) (not (equal? (hash-ref s 'account #f) id))) (unbox sessions-box)))
     (for ([s (in-list (unbox sessions-box))]
           #:when (not (member s kept)))
       (hash-remove! live-tokens (hash-ref s 'token "")))
     (set-box! sessions-box kept)
     (save-sessions!))))
