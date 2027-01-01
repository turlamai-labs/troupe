#lang racket/base

;; Accounts, sessions and the per-account file layout. One installation
;; serves one owner alone (a single default account that nobody signs in
;; to) or several people side by side, each with their own roster,
;; conversations, apps, settings and memory.
;;
;; The layout under the installation directory (pref-dir/Troupe):
;;
;;   accounts.json              the registry: id, name, role, password hash
;;   sessions.json              open sessions (token hashes), installation-wide
;;   workspaces.json            the workspaces: owner, members with their role
;;   accounts/<id>/workspaces/<ws>/agents.json  everything an account owns
;;   accounts/<id>/workspaces/<ws>/work/…       one directory per conversation
;;   accounts/<id>/workspaces/<ws>/agents/<agent-id>/memory|skills
;;   accounts/<id>/workspaces/<ws>/apps.json, apps/, schedules.json,
;;                 settings.json, connectors.json, audit.jsonl, delivery.json
;;
;; An account may belong to several workspaces; a session records which one
;; it currently uses. engines.json and environment.json stay at the root:
;; they describe this machine, not a person. The Core never looks at a
;; password; the HTTP layer resolves a request's session to an account id
;; and runs the handlers under (with-workspace id ws …).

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
         (only-in "account-id.rkt" current-apps-file)
         (prefix-in agents: "agents.rkt")
         (only-in "app-backends.rkt" current-backends-dir)
         (only-in "audit.rkt" audit-file)
         (only-in "connectors.rkt" current-connectors-file)
         (only-in "chat.rkt" current-workspace)
         (only-in "delivery.rkt" delivery-file)
         (only-in "history.rkt" current-history-dir)
         (only-in "memory.rkt" current-agents-dir)
         (only-in "schedules.rkt" current-schedules-file)
         (only-in "settings.rkt" current-settings-file current-workspace-instructions-file)
         (only-in "skills.rkt" current-skills-dir)
         (only-in "../engines/models.rkt" current-models-file))

;; The digest factory is pinned to libcrypto (as the updater does): the
;; default factory loads gmp, which is not on every host.
(crypto-factories (list libcrypto-factory))

(provide troupe-root
         (rename-out [id:default-account default-account]
                  [id:current-account current-account]
                  [id:current-workspace-id current-workspace-id]
                  [id:default-workspace-id default-workspace-id]
                  [id:account-from-environment account-from-environment])
         account-dir
         account-workspace-dir
         account-exists?
         account-ids
         account-name
         with-account
         with-workspace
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
         account-default-node
         account-set-default-node!
         account-platform-admin?
         account-set-platform-admin!
         password-hash
         password-matches?
         sessions-close-account!
         ;; sessions
         session-open!
         session-account
         session-record
         session-workspace
         session-set-workspace!
         session-touch!
         sessions-of-account
         session-close-by-id!
         session-reopen-by-id!
         session-close!
         session-lifetime
         session-cookie-name
         session-prefix
         account-snapshot
         restore-snapshot
         ;; workspaces
         default-workspace-name
         workspaces-file
         workspaces-load
         workspaces-save!
         find-workspace
         workspace-members
         workspace-member-role
         workspace-admin?
         workspace-owner
         account-workspaces
         resolve-session-workspace
         workspace-create!
         workspace-update!
         workspace-add-member!
         workspace-remove-member!
         ensure-default-workspace!
         add-account-to-default-workspace!)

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

(define (account-name id)
  (define a (account-record id))
  (and a (hash-ref a 'name "")))

;; ---------- registry -----------------------------------------------------------------------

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

(define (assoc-account id accounts)
  (for/first ([a (in-list accounts)] #:when (equal? (hash-ref a 'id #f) id)) a))

(define (account-update! id f)
  (define accounts (accounts-load))
  (define a (assoc-account id accounts))
  (and a (let ([updated (f a)])
           (accounts-save! (map (lambda (x) (if (equal? (hash-ref x 'id #f) id) updated x)) accounts))
           updated)))

;; A new account: the first one is the admin (the person who claimed this
;; installation); the others are members an admin invites. The id is made
;; from the name and made unique; an installation's first owner takes the
;; default directory (`#:id`), so the data the desktop already has stays
;; the owner's. The new account joins the default workspace as a member.
(define (account-create! name password [role #f] #:id [given-id #f] #:join-default? [join? #t])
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
  (when join? (add-account-to-default-workspace! id))
  record)

(define (account-set-password! id password)
  (account-update! id (lambda (a) (hash-set a 'password (password-hash password)))))

(define (account-remove! id)
  (accounts-save! (filter (lambda (a) (not (equal? (hash-ref a 'id #f) id))) (accounts-load)))
  ;; The account leaves every workspace. A workspace it owned alone goes
  ;; with the account; one with other members keeps them.
  (define kept-workspaces
    (filter values
      (for/list ([ws (in-list (workspaces-load))])
        (define kept-members
          (for/list ([m (in-list (workspace-members ws))]
                     #:unless (string=? (hash-ref m 'account #f) id))
            m))
        (define sole-owner? (null? kept-members))
        (and (not sole-owner?) (hash-set ws 'members kept-members)))))
  (workspaces-save! kept-workspaces)
  (sessions-close-account! id)
  (when (directory-exists? (account-dir id))
    (delete-directory/files (account-dir id)))
  id)

;; Platform admin: an account-level flag, not a workspace role. Only
;; platform admins mint codes and adjust workspace plans.
(define (account-platform-admin? id)
  (define a (account-record id))
  (and a (hash-ref a 'platformAdmin #f)))

(define (account-set-platform-admin! id flag)
  (account-update! id (lambda (a)
                        (if flag (hash-set a 'platformAdmin #t) (hash-remove a 'platformAdmin)))))

;; The account's default node for new agents: "auto" (pick an online
;; node at claim time) or a node id. Stored on the account record.
(define (account-default-node account)
  (define a (account-record account))
  (and a (or (hash-ref a 'defaultNode #f) "auto")))

(define (account-set-default-node! account value)
  (account-update! account (lambda (a) (hash-set a 'defaultNode value))))

;; ---------- passwords -----------------------------------------------------------------------

;; scrypt (libcrypto), N = 2^14, r = 8, p = 1; the parameters travel with
;; the hash so they can be raised later. Random bytes come from the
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

;; ---------- workspaces ----------------------------------------------------------------------

(define default-workspace-name "默认工作区")

(define (workspaces-file) (build-path (troupe-root) "workspaces.json"))

(define (workspaces-load)
  (define file (workspaces-file))
  (if (not (file-exists? file)) '()
      (with-handlers ([exn:fail? (lambda (_) '())])
        (define j (string->jsexpr (file->string file)))
        (define ws (hash-ref j 'workspaces (lambda () '())))
        (if (list? ws) ws '()))))

(define (workspaces-save! workspaces)
  (make-directory* (troupe-root))
  (define file (workspaces-file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (hasheq 'workspaces workspaces)))))
  (rename-file-or-directory tmp file #t))

(define (find-workspace id)
  (for/or ([ws (in-list (workspaces-load))])
    (and (string=? (hash-ref ws 'id "") id) ws)))

(define (workspace-members ws) (hash-ref ws 'members '()))

(define (workspace-member-role account ws)
  (for/or ([m (in-list (workspace-members ws))])
    (and (string=? (hash-ref m 'account "") account)
         (hash-ref m 'role "member"))))

(define (workspace-admin? account ws)
  (member (workspace-member-role account ws) '("owner" "admin")))

(define (workspace-owner ws) (hash-ref ws 'owner ""))

;; The default workspace: the admin account owns it, every other legacy
;; account is carried in as a member so nothing existing is locked out.
(define (default-workspace-record)
  (define others
    (for/list ([a (in-list (accounts-load))]
               #:unless (string=? (hash-ref a 'id "") id:default-account))
      (hasheq 'account (hash-ref a 'id "") 'role "member")))
  (hasheq 'id id:default-workspace-id
          'name default-workspace-name
          'createdAt (current-seconds)
          'owner id:default-account
          'members (cons (hasheq 'account id:default-account 'role "owner") others)))

(define (ensure-default-workspace!)
  (unless (find-workspace id:default-workspace-id)
    (workspaces-save! (cons (default-workspace-record) (workspaces-load))))
  (void))

(define (add-account-to-default-workspace! account)
  (ensure-default-workspace!)
  (define ws (find-workspace id:default-workspace-id))
  (when (and ws (not (workspace-member-role account ws)))
    (workspaces-save!
     (for/list ([w (in-list (workspaces-load))])
       (if (string=? (hash-ref w 'id "") id:default-workspace-id)
           (hash-set w 'members
                     (append (workspace-members w)
                             (list (hasheq 'account account 'role "member"))))
           w))))
  (void))

;; Workspace ids reuse the account id rules: lowercase letters, digits,
;; dashes. The slug comes from the name and is made unique.
(define (workspace-slug name)
  (define base (string-trim (regexp-replace* #rx"[^a-z0-9]+" (string-downcase (string-trim name)) "-") #rx"-"))
  (if (string=? base "") "workspace" base))

(define (workspace-create! owner name)
  (define base (workspace-slug name))
  (define ws-id
    (let loop ([candidate base] [n 1])
      (if (find-workspace candidate)
          (loop (format "~a-~a" base (add1 n)) (add1 n))
          candidate)))
  (define rec (hasheq 'id ws-id
                      'name (string-trim name)
                      'createdAt (current-seconds)
                      'owner owner
                      'members (list (hasheq 'account owner 'role "owner"))))
  (workspaces-save! (cons rec (workspaces-load)))
  rec)

(define (workspace-update! id name)
  (and (find-workspace id)
       (begin
         (workspaces-save!
          (map (lambda (w)
                 (if (equal? (hash-ref w 'id "") id)
                     (hash-set w 'name (string-trim name))
                     w))
               (workspaces-load)))
         (find-workspace id))))

;; Adds or updates a member. `role` is member or admin; the owner role is
;; never assigned here.
(define (workspace-add-member! ws-id account role)
  (define ws (find-workspace ws-id))
  (and ws
       (let ([role (if (member role '("member" "admin")) role "member")])
         (workspaces-save!
          (map (lambda (w)
                 (if (equal? (hash-ref w 'id "") ws-id)
                     (hash-set w 'members
                       (if (workspace-member-role account w)
                           (map (lambda (m)
                                  (if (equal? (hash-ref m 'account "") account)
                                      (hash-set m 'role role) m))
                                (workspace-members w))
                           (append (workspace-members w)
                                   (list (hasheq 'account account 'role role)))))
                     w))
               (workspaces-load)))
         (find-workspace ws-id))))

;; Removes a member. Refused when the account is the last owner: the
;; workspace would otherwise have nobody to manage it. Returns the updated
;; workspace, or #f when refused.
(define (workspace-remove-member! ws-id account)
  (define ws (find-workspace ws-id))
  (and ws
       (let ([remaining (filter (lambda (m)
                                   (not (equal? (hash-ref m 'account "") account)))
                                 (workspace-members ws))])
         (define remaining-owners
           (filter (lambda (m) (equal? (hash-ref m 'role "") "owner")) remaining))
         (if (null? remaining-owners)
             #f
             (begin
               (workspaces-save!
                (map (lambda (w)
                       (if (equal? (hash-ref w 'id "") ws-id)
                           (hash-set w 'members remaining)
                           w))
                     (workspaces-load)))
               (find-workspace ws-id))))))

;; The workspaces an account belongs to, with their role, for the switcher.
(define (account-workspaces account)
  (for/list ([ws (in-list (workspaces-load))]
             #:when (workspace-member-role account ws))
    (hasheq 'id (hash-ref ws 'id "") 'name (hash-ref ws 'name "")
            'role (workspace-member-role account ws))))

;; The workspace a session should run in: its recorded one when the account
;; still belongs to it, otherwise the account's first workspace. #f when
;; the account has no membership at all.
(define (resolve-session-workspace account ws)
  (define members (map (lambda (w) (hash-ref w 'id "")) (account-workspaces account)))
  (cond [(member ws members) ws]
        [(pair? members) (car members)]
        [else #f]))

;; ---------- sessions -----------------------------------------------------------------------

(define session-cookie-name "troupe_session")
(define session-lifetime (* 30 24 60 60))
;; How often a session's "last used" is written down: every request would
;; be a file write for a field that only needs minute precision.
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
;; Devices page shows next to the session. The session starts in the
;; default workspace until it is switched.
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
                                                       (hash-set* (hash-remove x 'offline) 'last now 'expires (+ now session-lifetime))
                                                       x))
                                       (unbox sessions-box)))
                        stored)
                      (let ([token (bytes->hex-string (crypto-random-bytes 32))])
                        (hash-set! live-tokens (session-token-hash token) token)
                        (set-box! sessions-box
                                  (map (lambda (x) (if (string=? (hash-ref x 'token "") hash)
                                                       (hash-set* (hash-remove x 'offline) 'token (session-token-hash token)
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
                                          'workspace (or (resolve-session-workspace account-id id:default-workspace-id)
                                                         id:default-workspace-id)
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

;; The session record a token opens, or #f. A signed-out (offline) record
;; is rejected until it is reopened, even though its token hash is still on
;; file.
(define (session-record token)
  (and (string? token) (> (string-length token) 0)
       (let ([h (session-token-hash token)])
         (for/first ([s (in-list (load-sessions))]
                     #:when (and (string=? (hash-ref s 'token "") h)
                                 (not (hash-ref s 'offline #f))
                                 (> (hash-ref s 'expires 0) (current-seconds))))
           s))))

;; The account a token opens, or #f.
(define (session-account token)
  (define s (session-record token))
  (and s (hash-ref s 'account #f)))

;; The workspace the session is currently in; legacy records without the
;; field fall back to the default workspace.
(define (session-workspace record)
  (define ws (and record (hash-ref record 'workspace #f)))
  (if (string? ws) ws id:default-workspace-id))

(define (session-set-workspace! token ws)
  (define h (session-token-hash token))
  (call-with-semaphore
   sessions-lock
   (lambda ()
     (load-sessions)
     (set-box! sessions-box
               (map (lambda (x) (if (string=? (hash-ref x 'token "") h)
                                    (hash-set x 'workspace ws) x))
                    (unbox sessions-box)))
     (save-sessions!)))
  ws)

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

;; The sessions of an account for the Devices page: the hash prefix stands
;; in for the token, which never leaves this module. `current` is the token
;; of the asking session, marked so the page can tell it apart. Signed-out
;; sessions stay on file (flagged `offline`) until they are reopened or
;; expire, so the page can show them as signed out.
(define (sessions-of-account account [current #f])
  (for/list ([s (in-list (load-sessions))]
             #:when (and (equal? (hash-ref s 'account #f) account) (live-session? s)))
    (hasheq 'id (substring (hash-ref s 'token "") 0 12)
            'account (hash-ref s 'account #f)
            'device (hash-ref s 'device "unknown")
            'last (hash-ref s 'last 0)
            'expires (hash-ref s 'expires 0)
            'workspace (session-workspace s)
            'offline (and (hash-ref s 'offline #f) #t)
            'current (and current (string=? (hash-ref s 'token "") (session-token-hash current)) #t))))

;; Signs one session out by the id the Devices page shows. The record stays
;; on file flagged `offline` (the token hash and expiry are kept) so an admin
;; or the owner can reopen it; the raw token stops working until then. The
;; account is checked so one account cannot end another's sessions. Returns
;; #t when a session matched.
(define (session-close-by-id! account id)
  (define prefix (if (and (string? id) (>= (string-length id) 8))
                     (substring id 0 (min 12 (string-length id)))
                     #f))
  (and prefix
       (call-with-semaphore
        sessions-lock
        (lambda ()
          (load-sessions)
          (define mine (filter (lambda (s) (and (equal? (hash-ref s 'account #f) account)
                                                (string-prefix? (hash-ref s 'token "") prefix)))
                               (unbox sessions-box)))
          (if (null? mine)
              #f
              (begin
                (set-box! sessions-box
                          (map (lambda (s) (if (member s mine) (hash-set s 'offline #t) s))
                               (unbox sessions-box)))
                (save-sessions!)
                #t))))))

;; Reopens a signed-out session: clears the offline flag so its token works
;; again. The record must still exist and not have expired. Returns the
;; reopened record, or #f when the id matches nothing usable.
(define (session-reopen-by-id! account id)
  (define prefix (if (and (string? id) (>= (string-length id) 8))
                     (substring id 0 (min 12 (string-length id)))
                     #f))
  (and prefix
       (call-with-semaphore
        sessions-lock
        (lambda ()
          (load-sessions)
          (define target
            (for/or ([s (in-list (unbox sessions-box))]
                     #:when (and (equal? (hash-ref s 'account #f) account)
                                 (string-prefix? (hash-ref s 'token "") prefix)
                                 (live-session? s)))
              s))
          (and target
               (let ([target-hash (hash-ref target 'token "")])
                 (set-box! sessions-box
                           (map (lambda (s) (if (string=? (hash-ref s 'token "") target-hash)
                                                (hash-remove s 'offline) s))
                                (unbox sessions-box)))
                 (save-sessions!)
                 (for/or ([x (in-list (unbox sessions-box))]
                          #:when (string=? (hash-ref x 'token "") target-hash))
                   x)))))))

;; The short session id a record shows on the Devices page: the hash
;; prefix, never the token itself. #f when the session is gone.
(define (session-prefix token)
  (define s (session-record token))
  (and s (substring (hash-ref s 'token "") 0 12)))

(define (session-close! token)
  ;; A record loaded from disk carries no token: then there is no session to end.
  (when (and (string? token) (non-empty-string? token))
  (define h (session-token-hash token))
  (hash-remove! live-tokens h)
  (call-with-semaphore
   sessions-lock
   (lambda ()
     (load-sessions)
     (set-box! sessions-box (filter (lambda (s) (not (string=? (hash-ref s 'token "") h))) (unbox sessions-box)))
     (save-sessions!)))))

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

;; ---------- per-account layout -------------------------------------------------------------

(define (account-workspace-dir id ws)
  (build-path (account-dir id) "workspaces" ws))

;; Every per-account parameter, pointed at one account's workspace files.
(define (account-files id [ws id:default-workspace-id])
  (define dir (account-workspace-dir id ws))
  (list (cons agents:current-agents-file (build-path dir "agents.json"))
        (cons current-backends-dir (build-path dir "apps"))
        (cons current-apps-file (build-path dir "apps.json"))
        (cons audit-file (build-path dir "audit.jsonl"))
        (cons current-connectors-file (build-path dir "connectors.json"))
        (cons current-workspace (build-path dir "work"))
        (cons delivery-file (build-path dir "delivery.json"))
        (cons current-history-dir (build-path dir "work"))
        (cons current-agents-dir (build-path dir "agents"))
        (cons current-skills-dir (build-path dir "skills"))
        (cons current-models-file (build-path dir "models.json"))
        (cons current-schedules-file (build-path dir "schedules.json"))
        (cons current-settings-file (build-path dir "settings.json"))
        (cons current-workspace-instructions-file (build-path dir "instructions.md"))))

;; Nests one parameterize per binding, left to right.
(define (parameterize-nested bindings thunk)
  (if (null? bindings)
      (thunk)
      (parameterize ([(caar bindings) (cadar bindings)])
        (parameterize-nested (cdr bindings) thunk))))

;; Runs thunk for one account in one workspace, pointing every per-account
;; parameter at that account's files. The directory exists before the
;; parameters are read, so the first read sees an empty store.
(define (with-workspace id ws thunk)
  (make-directory* (account-workspace-dir id ws))
  (define bindings
    (append (list (list id:current-account id)
                  (list id:current-workspace-id ws))
            (for/list ([pair (in-list (account-files id ws))])
              (list (car pair) (cdr pair)))))
  (parameterize-nested bindings thunk))

;; Kept for callers that do not care which workspace: the account's own
;; default workspace.
(define (with-account id thunk)
  (with-workspace id id:default-workspace-id thunk))

(define (call-with-account id thunk) (with-account id thunk))

;; Snapshot the account-scoped parameters. A streaming response writes its
;; body after the request wrapper's dynamic extent has exited, so the writer
;; thread restores these from the snapshot instead of the installation
;; defaults.
(define (account-snapshot id [ws id:default-workspace-id])
  (append (list (cons id:current-account id) (cons id:current-workspace-id ws))
          (for/list ([p (in-list (account-files id ws))])
            (cons (car p) ((car p))))))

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

;; ---------- migration -----------------------------------------------------------------------

(define (root-file name) (build-path (troupe-root) name))

;; Legacy per-account items at accounts/<id>/, moved into
;; accounts/<id>/workspaces/<default>/. A move, not a copy: no backup is
;; kept. Directories and files alike; missing items are skipped.
(define legacy-account-items
  '("agents.json" "work" "agents" "apps.json" "apps" "schedules.json"
    "settings.json" "connectors.json" "audit.jsonl" "delivery.json" "members.json"))

;; Before accounts, everything an account owns lay at the root. The first
;; start with accounts moves it into the default account; a file already
;; in the account's directory wins over the root one. Then every account's
;; own files move one layer deeper, under the default workspace. Returns
;; the names moved from the root (the legacy pre-accounts layout).
(define (migrate-legacy-layout!)
  (define moved '())
  (define legacy-root-names legacy-account-items)
  (when (directory-exists? (troupe-root))
    (define target (account-dir id:default-account))
    (for ([name (in-list legacy-root-names)]
          #:when (and (path-exists? (root-file name))
                      (not (path-exists? (build-path target name)))))
      (make-directory* target)
      (rename-file-or-directory (root-file name) (build-path target name) #t)
      (set! moved (cons name moved))))
  ;; Per-account files into accounts/<id>/workspaces/<default>/.
  (define accounts-dir (sessions-dir))
  (when (directory-exists? accounts-dir)
    (for ([entry (in-list (directory-list accounts-dir))])
      (define adir (build-path accounts-dir entry))
      (when (directory-exists? adir)
        (define ws-dir (build-path adir "workspaces" id:default-workspace-id))
        ;; The workspace directory may already exist (a startup path
        ;; creates it before the migration runs); only the items decide.
        (for ([item (in-list legacy-account-items)])
          (define from (build-path adir item))
          (define to (build-path ws-dir item))
          (when (and (path-exists? from) (not (path-exists? to)))
            (make-directory* ws-dir)
            (rename-file-or-directory from to #t)
            (eprintf "troupe: migrated accounts/~a/~a -> workspaces/~a/~a~n"
                     entry item id:default-workspace-id item))))))
  ;; The registry keeps its own workspaces.json; a fresh one carries the
  ;; default workspace owned by the admin account.
  (ensure-default-workspace!)
  moved)
