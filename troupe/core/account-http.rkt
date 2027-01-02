#lang racket/base

;; Accounts, sessions and workspaces over the transports. Every route runs
;; for one account in one workspace: the account a session cookie (or
;; X-Troupe-Session header) opens, or the default account when nobody has
;; signed in yet or the request comes from the desktop shell itself. Once an
;; installation has accounts, a browser without a session gets 401
;; account-required until it signs in. The sign-in routes are defined here
;; and stay open.

(require glaze
         glaze/api-macros
         glaze/types
         (only-in racket/list first append-map)
         (only-in racket/string string-join string-split string-trim string-prefix?)
         (only-in web-server/http/bindings request-headers)
         (only-in web-server/http/request-structs header)
         (only-in web-server/http/response-structs response response/full response? response-output)
         json
         "account-id.rkt"
         "accounts.rkt")
(require (only-in "accounts.rkt" session-account session-record session-workspace
                  session-set-workspace! sessions-of-account session-close-by-id!
                  session-reopen-by-id! resolve-session-workspace
                  account-snapshot restore-snapshot
                  account-record account-name account-ids accounts-load
                  find-workspace workspace-members workspace-member-role
                  workspace-admin? account-workspaces workspace-create!
                  workspace-update! workspace-add-member! workspace-remove-member!
                  with-workspace default-workspace-id account-exists?)
         (only-in "entitlements.rkt" workspace-plan-value workspace-expired?
                  seat-available? code-record code-usable? code-bind!
                  workspace-set-plan!)
         (only-in "settings.rkt" workspace-instructions set-workspace-instructions!
                  workspace-instructions-max-bytes)
         (only-in "platform.rkt" registration-mode set-registration-mode!
                  platform-admin?))

(provide wrap-routes-for-accounts
         account-routes
         native-request?
         request-account
         request-admin
         request-session-token
         request-device-name
         session-cookie
         account->value
         json-response/status
         read-only-response
         request-workspace-record
         seat-limit-response
         current-http-request)

;; The raw request of the route being served, for the sign-in routes that
;; read the session cookie and answer with a Set-Cookie header.
(define current-http-request (make-parameter #f))

;; ---------- request identity -------------------------------------------------

;; A request header by name (the bindings module lower-cases the names).
(define (header-text req name)
  (cond [(assq name (request-headers req)) => cdr] [else #f]))

(define (cookie-token cookie-string)
  (and cookie-string
       (for/or ([part (in-list (string-split cookie-string ";"))])
         (define kv (string-split (string-trim part) "="))
         (and (>= (length kv) 2)
              (string=? (first kv) session-cookie-name)
              (string-join (cdr kv) "=")))))

;; The session token a request carries, or #f.
(define (request-session-token req)
  (or (header-text req 'x-troupe-session)
      (let ([c (header-text req 'cookie)])
        (and c (cookie-token c)))))

;; A request from the desktop shell's own window: it carries the API token
;; main.rkt minted for the shell. Only that WebView is given the token, so
;; the window is the owner and never signs in.
(define (native-request? req)
  (define mine (shell-token))
  (and mine
       (let ([cookie (header-text req 'cookie)])
         (or (equal? mine (header-text req 'x-glaze-token))
             (and cookie
                  (for/or ([part (in-list (string-split cookie ";"))])
                    (equal? (string-trim part) (string-append "glaze_token=" mine))))))))

;; The account a request runs for, or #f when it must sign in first.
(define (request-account req)
  (define token (request-session-token req))
  (define from-session (and token (session-account token)))
  (define account
    (or (and from-session (account-exists? from-session) from-session)
        (and (or (native-request? req) (null? (accounts-load)))
             default-account)))
  ;; A request that a session carried counts as use of that session, so
  ;; the Devices page can say when it was last seen.
  (and account from-session (session-touch! token))
  account)

;; The session record the request carries, or #f.
(define (request-session-record req)
  (define token (request-session-token req))
  (and token (session-record token)))

;; The workspace the session currently uses; a session-less request runs
;; in the default workspace.
(define (request-workspace req)
  (session-workspace (request-session-record req)))

;; The workspace a request should run in: the session's recorded one when
;; the account still belongs to it, otherwise the account's first workspace.
;; A stored session can point at a workspace the account left (or one it
;; never joined, as with a freshly registered account), so the request
;; scope falls back instead of refusing every route.
(define (request-effective-workspace req)
  (define account (request-account req))
  (define ws (request-workspace req))
  (if account (or (resolve-session-workspace account ws) ws) ws))

;; The name of the device a sign-in came from, read from the User-Agent
;; header: "<browser> on <system>", or "unknown" when the header says
;; nothing recognised. It is a label for the owner, not an identity.
(define (node-system suffix)
  (define s (string-downcase suffix))
  (cond [(member s '("windows" "win32")) "Windows"]
        [(member s '("macos" "macosx" "darwin" "ios")) "macOS"]
        [(member s '("linux" "x11")) "Linux"]
        [else #f]))

(define (request-device-name req)
  (define ua (or (header-text req 'user-agent) ""))
  (define node-match (regexp-match #rx"^troupe-node/([^ ]+)" ua))
  (if node-match
      ;; An engine node signs in from the desktop app: the UA carries the
      ;; platform, so the label reads "Troupe node on <system>".
      (let ([sys (node-system (cadr node-match))])
        (if sys (format "Troupe node on ~a" sys) "Troupe node"))
      (let ([system
             (cond [(regexp-match? #rx"iPhone" ua) "iPhone"]
                   [(regexp-match? #rx"iPad" ua) "iPad"]
                   [(regexp-match? #rx"Android" ua) "Android"]
                   [(regexp-match? #rx"Macintosh|Mac OS X" ua) "macOS"]
                   [(regexp-match? #rx"Windows" ua) "Windows"]
                   [(regexp-match? #rx"Linux|X11" ua) "Linux"]
                   [else #f])]
            [browser
             (cond [(regexp-match? #rx"Edg/" ua) "Edge"]
                   [(regexp-match? #rx"Firefox/" ua) "Firefox"]
                   [(regexp-match? #rx"Chrome/" ua) "Chrome"]
                   [(regexp-match? #rx"Safari/" ua) "Safari"]
                   [(regexp-match? #rx"curl/" ua) "curl"]
                   [(regexp-match? #rx"^troupe-cli" ua) "troupe-cli"]
                   [else #f])])
        (cond [(and browser system) (format "~a on ~a" browser system)]
              [(or browser system) (or browser system)]
              [else "unknown"]))))

;; ---------- responses ------------------------------------------------------------

(define (json-response/status status data [extra-headers '()])
  (response/full status
                 (if (= status 200) #"OK" #"Error")
                 (current-seconds)
                 #"application/json; charset=utf-8"
                 extra-headers
                 (list (string->bytes/utf-8 (jsexpr->string data)))))

;; Behind a reverse proxy that terminates TLS, the request says so with
;; X-Forwarded-Proto; the loopback server is reachable only through that
;; proxy (or not at all from outside), so the header is trusted and the
;; cookie gets Secure. The desktop shell and the LAN proxy never send it.
(define (cookie-secure?)
  (define req (current-http-request))
  (define v (and req (header-text req 'x-forwarded-proto)))
  (define proto (cond [(not v) ""] [(regexp-match? #rx"," v) (car (string-split v ","))] [else v]))
  (string=? (string-trim proto) "https"))

(define (cookie-flags)
  (if (cookie-secure?) "; Secure" ""))

(define (session-cookie token)
  (header #"Set-Cookie"
          (string->bytes/utf-8
           (format "~a=~a; Path=/; HttpOnly; SameSite=Strict~a; Max-Age=~a"
                   session-cookie-name token (cookie-flags) session-lifetime))))

(define (clear-cookie)
  (header #"Set-Cookie"
          (string->bytes/utf-8
           (format "~a=; Path=/; HttpOnly; SameSite=Strict~a; Max-Age=0" session-cookie-name (cookie-flags)))))

;; The desktop window on the Devices page: the owner's own computer,
;; which never signs in.
(define local-device-id "local")

(define (local-device-row)
  (hasheq 'id local-device-id
          'device (format "Troupe on ~a" (case (system-type 'os) [(macosx) "macOS"] [(windows) "Windows"] [else "Linux"]))
          'last (current-seconds)
          'current #t
          'local #t))

(define (account->value a)
  (hasheq 'id (hash-ref a 'id) 'name (hash-ref a 'name) 'role (hash-ref a 'role "member")
          'created (hash-ref a 'created 0)
          'platformAdmin (and (hash-ref a 'platformAdmin #f) #t)))

;; ---------- workspace JSON ---------------------------------------------------------

;; One membership row: account id, display name and role.
(define (member-value m)
  (define acc (hash-ref m 'account ""))
  (hasheq 'account acc
          'name (or (account-name acc) acc)
          'role (hash-ref m 'role "member")))

;; A workspace in the switcher's shape. Owner/admin see the full member
;; list; a plain member sees only the count.
(define (workspace-value ws account)
  (define role (workspace-member-role account ws))
  (define base (hasheq 'id (hash-ref ws 'id "")
                       'name (hash-ref ws 'name "")
                       'role (or role "member")
                       'plan (workspace-plan-value ws)))
  (if (workspace-admin? account ws)
      (hash-set base 'members (map member-value (workspace-members ws)))
      (hash-set base 'memberCount (length (workspace-members ws)))))

;; Resolve an account by id or by display name, returning the account id.
(define (resolve-account input)
  (for/or ([a (in-list (accounts-load))])
    (define aid (hash-ref a 'id ""))
    (define nm (hash-ref a 'name ""))
    (and (or (equal? aid input) (equal? nm input)) aid)))

;; The account of the request, in the page's shape, with the current
;; workspace and the workspaces the switcher can pick.
(define (me-value req)
  (define id (request-account req))
  (cond
    [(not id)
     (hasheq 'ok #f 'error "account-required")]
    [else
     (define a (or (account-record id) (hasheq 'id id 'name "Owner" 'role "admin" 'created 0)))
     (define current (request-effective-workspace req))
     (define ws (find-workspace current))
     (hasheq 'ok #t 'account (account->value a) 'claimed (not (null? (accounts-load)))
             'workspace current
             'workspacePlan (and ws (workspace-plan-value ws))
             'registration (registration-mode)
             'workspaces (account-workspaces id))]))

;; ---------- routes ----------------------------------------------------------------

(define (name-row row)
  (hash-set row 'name (or (account-name (hash-ref row 'account "")) "")))

(define-api-routes account-routes
  [(POST "api/account/me" #:returns GValue)
   (account-me)
   (me-value (current-http-request))]

  [(POST "api/account/claim" #:returns GValue)
   (account-claim [name GString] [password GString])
   (cond
     [(not (null? (accounts-load))) (error-response 409 "already claimed" "already-claimed")]
     [(< (string-length (string-trim password)) 8)
      (error-response 400 "password too short (8 characters at least)" "weak-password")]
     [else
      ;; The owner's account takes over the data the installation already
      ;; has (the default directory), so the desktop shell keeps its agents,
      ;; conversations and settings.
      (define a (account-create! (string-trim name) password #:id default-account))
      ;; The bootstrap owner is the platform admin.
      (account-set-platform-admin! (hash-ref a 'id) #t)
      (define token (session-open! (hash-ref a 'name) password (request-device-name (current-http-request))))
      (json-response/status 200 (hasheq 'ok #t 'account (account->value a)) (list (session-cookie token)))])]

  ;; Hosted sign-up: the new account gets its own workspace. In "code"
  ;; mode the activation code must exist, be unused and not revoked, and
  ;; its plan binds to the new workspace; in "open" mode no code is needed.
  [(POST "api/account/register" #:returns GValue)
   (account-register [name GString] [password GString] [code GString ""])
   (define req (current-http-request))
   (define trimmed-name (string-trim name))
   (define trimmed-password (string-trim password))
   (define trimmed-code (string-trim code))
   (define mode (registration-mode))
   (define rec (and (not (equal? mode "open")) (code-record trimmed-code)))
   (cond
     [(< (string-length trimmed-name) 1)
      (error-response 400 "name required" "name-required")]
     [(< (string-length trimmed-password) 8)
      (error-response 400 "password too short (8 characters at least)" "weak-password")]
     [(ormap (lambda (a) (equal? (string-trim (hash-ref a 'name "")) trimmed-name))
             (accounts-load))
      (error-response 409 "name already taken" "name-taken")]
     [(and (not (equal? mode "open")) (zero? (string-length trimmed-code)))
      (error-response 400 "activation code required" "code-required")]
     [(and (not (equal? mode "open")) (not rec))
      (error-response 400 "invalid activation code" "invalid-code")]
     [(and rec (hash-ref rec 'revoked #f))
      (error-response 403 "activation code revoked" "code-revoked")]
     [(and rec (hash-ref rec 'usedBy #f))
      (error-response 403 "activation code already used" "code-used")]
     [else
      (define a (account-create! trimmed-name trimmed-password "member" #:join-default? #f))
      (define ws (workspace-create! (hash-ref a 'id) trimmed-name))
      (define ws-id (hash-ref ws 'id))
      (when rec
        (define plan (hash-ref rec 'plan (hasheq)))
        (workspace-set-plan! ws-id (hash-set plan 'code trimmed-code))
        (code-bind! trimmed-code (hash-ref a 'id) ws-id))
      (define ws* (find-workspace ws-id))
      (define token (session-open! trimmed-name trimmed-password (request-device-name req)))
      (json-response/status 200
       (hasheq 'ok #t 'account (account->value a)
               'workspace (workspace-value ws* (hash-ref a 'id)))
       (list (session-cookie token)))])]

  ;; Platform admin: switch the registration mode. Workspace roles do not
  ;; grant this; it is the account-level platformAdmin flag.
  [(POST "api/platform/registration-mode" #:returns GValue)
   (platform-registration-mode [mode GString])
   (define req (current-http-request))
   (define id (request-account req))
   (cond
     [(not id) (error-response 401 "account required" "account-required")]
     [(not (platform-admin? id)) (error-response 403 "platform admin only" "forbidden")]
     [else
      (define m (set-registration-mode! mode))
      (hasheq 'ok #t 'registration m)])]

  [(POST "api/account/login" #:returns GValue)
   (account-login [name GString] [password GString])
   (define token (session-open! name password (request-device-name (current-http-request))))
   (if token
       (let ([a (account-record (session-account token))])
         (json-response/status 200 (hasheq 'ok #t 'account (account->value a))
                               (list (session-cookie token)
                                     (header #"X-Troupe-Session" (string->bytes/utf-8 token)))))
       (error-response 401 "wrong name or password" "bad-credentials"))]

  ;; The desktop window hands the session it saved to the server's page
  ;; it opens: the page adopts it, the cookie carries it from there.
  [(POST "api/account/adopt" #:returns GValue)
   (account-adopt [token GString])
   (if (and token (session-account token) (account-exists? (session-account token)))
       (json-response/status 200 (hasheq 'ok #t) (list (session-cookie token)))
       (error-response 401 "unknown session" "bad-credentials"))]

  [(POST "api/account/logout" #:returns GValue)
   (account-logout)
   (define token (request-session-token (current-http-request)))
   (when token (session-close! token))
   (json-response/status 200 (hasheq 'ok #t) (list (clear-cookie)))]

  [(POST "api/account/password" #:returns GValue)
   (account-password [oldPassword GString] [newPassword GString])
   (define id (request-account (current-http-request)))
   (define a (and id (account-record id)))
   (cond
     [(not id) (error-response 401 "account required" "account-required")]
     [(not (and a (password-matches? oldPassword (hash-ref a 'password ""))))
      (error-response 403 "wrong password" "bad-credentials")]
     [(< (string-length newPassword) 8)
      (error-response 400 "password too short (8 characters at least)" "weak-password")]
     [else
      (account-set-password! id newPassword)
      (sessions-close-account! id)
      (define token (session-open! (hash-ref a 'name) newPassword))
      (json-response/status 200 (hasheq 'ok #t) (list (session-cookie token)))])]

  ;; The admin invites: a new member gets a name and a first password.
  [(POST "api/accounts/create" #:returns GValue)
   (accounts-create [name GString] [password GString])
   (define req (current-http-request))
   (define admin (request-admin req))
   (define ws (find-workspace default-workspace-id))
   (cond
     [(not admin) (error-response 403 "admin only" "forbidden")]
     [(read-only-response ws)]
     [(seat-limit-response ws)]
     [(< (string-length (string-trim password)) 8)
      (error-response 400 "password too short (8 characters at least)" "weak-password")]
     [else (hasheq 'ok #t 'account (account->value (account-create! (string-trim name) password)) 'accounts (accounts-value))])]

  [(POST "api/accounts/remove" #:returns GValue)
   (accounts-remove [id GString])
   (define admin (request-admin (current-http-request)))
   (cond
     [(not admin) (error-response 403 "admin only" "forbidden")]
     [(equal? id admin) (error-response 400 "the admin cannot be removed" "protected")]
     [else
      (account-remove! id)
      (sessions-close-account! id)
      (hasheq 'ok #t 'accounts (accounts-value))])]

  [(POST "api/accounts/password" #:returns GValue)
   (accounts-password [id GString] [password GString])
   (define admin (request-admin (current-http-request)))
   (cond
     [(not admin) (error-response 403 "admin only" "forbidden")]
     [(not (account-record id)) (error-response 404 "no such account" "not-found")]
     [(< (string-length password) 8)
      (error-response 400 "password too short (8 characters at least)" "weak-password")]
     [else
      (account-set-password! id password)
      (sessions-close-account! id)
      (hasheq 'ok #t 'accounts (accounts-value))])]

  ;; The Devices page: a member sees their own sessions; an admin sees all
  ;; sessions, each tagged with the account it belongs to.
  [(POST "api/account/sessions" #:returns GValue)
   (account-sessions)
   (define req (current-http-request))
   (define token (request-session-token req))
   (define id (and token (session-account token)))
   (cond
     [id
      (define rows
        (if (request-admin req)
            (append-map (lambda (aid) (sessions-of-account aid token)) (account-ids))
            (sessions-of-account id token)))
      (hasheq 'ok #t 'sessions (map name-row rows))]
     ;; The desktop window is the owner without a session: it is listed
     ;; as this device and never asked to sign in.
     [(native-request? req) (hasheq 'ok #t 'sessions (list (local-device-row)))]
     [else (error-response 401 "account required" "account-required")])]

  ;; Ends one session by the id the list shows. Ending the asking
  ;; session is allowed; ending another account's session is admin-only.
  [(POST "api/account/sessions/close" #:returns GValue)
   (account-sessions-close [id GString])
   (define req (current-http-request))
   (define token (request-session-token req))
   (define account (and token (session-account token)))
   (define (refresh-rows)
     (define rows
       (if (request-admin req)
           (append-map (lambda (aid) (sessions-of-account aid token)) (account-ids))
           (sessions-of-account account token)))
     (map name-row rows))
   (cond
     ;; The desktop window's own row is not a session; closing it is a no-op.
     [(and (not account) (native-request? req) (string=? id local-device-id))
      (hasheq 'ok #t 'sessions (list (local-device-row)))]
     [(not account) (error-response 401 "account required" "account-required")]
     [else
      ;; Find the session being closed so a member cannot end another
      ;; account's session; only an admin may.
      (define all (append-map (lambda (aid) (sessions-of-account aid token)) (account-ids)))
      (define target
        (for/or ([row (in-list all)])
          (and (string-prefix? (hash-ref row 'id "") id) (hash-ref row 'account ""))))
      (cond
        [(and target (not (equal? target account)) (not (request-admin req)))
         (error-response 403 "admin only" "forbidden")]
        [(session-close-by-id! (or target account) id)
         (hasheq 'ok #t 'sessions (refresh-rows))]
        [else (error-response 404 "no such session" "not-found")])])]

  ;; Reopens a signed-out session by the id the list shows. The owner may
  ;; reopen their own session; reopening another account's session is
  ;; admin-only. Unknown or expired ids answer 404 not-found.
  [(POST "api/account/sessions/reopen" #:returns GValue)
   (account-sessions-reopen [id GString])
   (define req (current-http-request))
   (define token (request-session-token req))
   (define account (and token (session-account token)))
   (define (refresh-rows)
     (define rows
       (if (request-admin req)
           (append-map (lambda (aid) (sessions-of-account aid token)) (account-ids))
           (sessions-of-account account token)))
     (map name-row rows))
   (cond
     [(not account) (error-response 401 "account required" "account-required")]
     [else
      (define all (append-map (lambda (aid) (sessions-of-account aid token)) (account-ids)))
      (define target
        (for/or ([row (in-list all)])
          (and (string-prefix? (hash-ref row 'id "") id) (hash-ref row 'account ""))))
      (cond
        [(and target (not (equal? target account)) (not (request-admin req)))
         (error-response 403 "admin only" "forbidden")]
        [(session-reopen-by-id! (or target account) id)
         (define rows (refresh-rows))
         (define row (for/or ([r (in-list rows)] #:when (string-prefix? (hash-ref r 'id "") id)) r))
         (hasheq 'ok #t 'session (or row (hasheq)) 'sessions rows)]
        [else (error-response 404 "no such session" "not-found")])])]

  [(POST "api/accounts" #:returns GValue)
   (accounts)
   (if (request-admin (current-http-request))
       (hasheq 'ok #t 'accounts (accounts-value))
       (error-response 403 "admin only" "forbidden"))]

  ;; ---------- workspaces ---------------------------------------------------------

  ;; The workspaces of the signed-in account, with the current one marked.
  [(POST "api/workspaces" #:returns GValue)
   (workspaces-list)
   (define req (current-http-request))
   (define id (request-account req))
   (cond
     [(not id) (error-response 401 "account required" "account-required")]
     [else
      (define current (request-effective-workspace req))
      (hasheq 'ok #t 'current current
              'instructions (workspace-instructions)
              'workspaces
              (map (lambda (w)
                     (workspace-value (find-workspace (hash-ref w 'id "")) id))
                   (account-workspaces id)))])]

  ;; Create a workspace: owner/admin of the current workspace may do it;
  ;; the creator becomes the new workspace's owner.
  [(POST "api/workspaces/create" #:returns GValue)
   (workspaces-create [name GString])
   (define req (current-http-request))
   (define id (request-account req))
   (cond
     [(not id) (error-response 401 "account required" "account-required")]
     [(not (workspace-admin? id (find-workspace (request-workspace req))))
      (error-response 403 "仅工作区所有者或管理员可创建工作区" "forbidden")]
     [else
      (define rec (workspace-create! id name))
      (hasheq 'ok #t 'workspace (workspace-value rec id))])]

  ;; Rename a workspace: its owner or admin.
  [(POST "api/workspaces/update" #:returns GValue)
   (workspaces-update [id GString] [name GString])
   (define req (current-http-request))
   (define account (request-account req))
   (define ws (and account (find-workspace id)))
   (cond
     [(not account) (error-response 401 "account required" "account-required")]
     [(not ws) (error-response 404 "no such workspace" "not-found")]
     [(not (workspace-admin? account ws))
      (error-response 403 "仅工作区所有者或管理员可修改" "forbidden")]
     [(read-only-response ws)]
     [else
      (define rec (workspace-update! id name))
      (hasheq 'ok #t 'workspace (workspace-value rec account))])]

  ;; The workspace-wide standing text: owner/admin only; members read it on
  ;; the workspaces list but cannot change it. An empty text clears the file.
  [(POST "api/workspaces/instructions" #:returns GValue)
   (workspaces-instructions [text GString])
   (define req (current-http-request))
   (define account (request-account req))
   (define ws (and account (find-workspace (request-workspace req))))
   (cond
     [(not account) (error-response 401 "account required" "account-required")]
     [(not ws) (error-response 404 "no such workspace" "not-found")]
     [(not (workspace-admin? account ws))
      (error-response 403 "仅工作区所有者或管理员可修改" "forbidden")]
     [(> (bytes-length (string->bytes/utf-8 (or text ""))) workspace-instructions-max-bytes)
      (error-response 400 "instructions are limited to 64 KB" "too-long")]
     [else
      (set-workspace-instructions! text)
      (hasheq 'ok #t 'instructions (workspace-instructions))])]

  ;; Switch the session to another workspace the account belongs to.
  [(POST "api/workspaces/switch" #:returns GValue)
   (workspaces-switch [id GString])
   (define req (current-http-request))
   (define token (request-session-token req))
   (define account (and token (session-account token)))
   (define ws (find-workspace id))
   (cond
     [(not account) (error-response 401 "account required" "account-required")]
     [(not ws) (error-response 404 "no such workspace" "not-found")]
     [(not (workspace-member-role account ws))
      (error-response 403 "not a member" "not-a-member")]
     [else
      (session-set-workspace! token id)
      (hasheq 'ok #t 'current id 'workspace (workspace-value ws account))])]

  ;; List a workspace's members: owner/admin only.
  [(POST "api/workspaces/members" #:returns GValue)
   (workspaces-members [id GString])
   (define req (current-http-request))
   (define account (request-account req))
   (define ws (and account (find-workspace id)))
   (cond
     [(not account) (error-response 401 "account required" "account-required")]
     [(not ws) (error-response 404 "no such workspace" "not-found")]
     [(not (workspace-admin? account ws))
      (error-response 403 "仅工作区所有者或管理员可查看成员" "forbidden")]
     [else (hasheq 'ok #t 'members (map member-value (workspace-members ws)))])]

  ;; Add or update a member. The account must exist; role is member or
  ;; admin; the owner role cannot be assigned here.
  [(POST "api/workspaces/members/add" #:returns GValue)
   (workspaces-members-add [id GString] [account GString] [role GString])
   (define req (current-http-request))
   (define actor (request-account req))
   (define ws (and actor (find-workspace id)))
   (define target (resolve-account account))
   (cond
     [(not actor) (error-response 401 "account required" "account-required")]
     [(not ws) (error-response 404 "no such workspace" "not-found")]
     [(not (workspace-admin? actor ws))
      (error-response 403 "仅工作区所有者或管理员可管理成员" "forbidden")]
     [(read-only-response ws)]
     [(not target) (error-response 404 "账户不存在" "not-found")]
     [(and (not (workspace-member-role target ws)) (seat-limit-response ws))]
     [else
      (define rec (workspace-add-member! id target role))
      (hasheq 'ok #t 'members (map member-value (workspace-members rec)))])]

  ;; Remove a member. The last owner cannot be removed.
  [(POST "api/workspaces/members/remove" #:returns GValue)
   (workspaces-members-remove [id GString] [account GString])
   (define req (current-http-request))
   (define actor (request-account req))
   (define ws (and actor (find-workspace id)))
   (define target (resolve-account account))
   (cond
     [(not actor) (error-response 401 "account required" "account-required")]
     [(not ws) (error-response 404 "no such workspace" "not-found")]
     [(not (workspace-admin? actor ws))
      (error-response 403 "仅工作区所有者或管理员可管理成员" "forbidden")]
     [(read-only-response ws)]
     [(not target) (error-response 404 "账户不存在" "not-found")]
     [else
      (define rec (workspace-remove-member! id target))
      (if rec
          (hasheq 'ok #t 'members (map member-value (workspace-members rec)))
          (error-response 400 "不能移除唯一的所有者" "last-owner"))])])

;; The admin's id when the request is signed in as the admin, else #f.
(define (request-admin req)
  (define id (request-account req))
  (and id
       (let ([a (account-record id)])
         (and a (string=? (hash-ref a 'role "member") "admin") id))))

;; A workspace past its expiry is read-only: sign-in, history and export
;; still work, every write is refused with workspace-expired. Returns the
;; 403 response when the workspace is expired, else #f.
(define (read-only-response ws)
  (and (workspace-expired? ws)
       (error-response 403 "已到期，请联系开通方" "workspace-expired")))

;; The record of the workspace the request runs in, or #f.
(define (request-workspace-record req)
  (find-workspace (request-workspace req)))

;; Refusal when the workspace's member seats are full. Returns the 403
;; response, else #f.
(define (seat-limit-response ws)
  (and (not (seat-available? ws))
       (error-response 403 "工作区成员数已达上限" "seat-limit")))

(define (accounts-value)
  (map account->value (accounts-load)))

;; ---------- wrapping -----------------------------------------------------------------

;; Routes that work without a session: the shell's startup calls and the
;; sign-in routes.
(define open-paths
  (list "api/health" "api/app/meta" "api/engines" "api/account/me" "api/account/claim"
        "api/account/login" "api/account/logout" "api/account/register" "api/account/adopt"))

;; Account-level and workspace routes stay reachable even when the session's
;; current workspace is gone; the workspace routes enforce their own role
;; checks, and the switcher is how a session recovers into another workspace.
(define exempt-prefixes
  (list "api/account" "api/accounts" "api/workspaces" "api/entitlements" "api/platform"))

(define (route-path r)
  (string-join (map (lambda (s) (if (param? s) ":param" s)) (route-segments r)) "/"))

(define (exempt-path? p)
  (or (member p open-paths)
      (ormap (lambda (pre) (string-prefix? p pre)) exempt-prefixes)))

;; Rebuilds every route so its handler runs under the request's account
;; and workspace. `extra` holds route tables from neighbouring modules
;; (the node routes), appended the same way account-routes are.
(define (wrap-routes-for-accounts routes [extra '()])
  (define make-route
    (struct-type-make-constructor (let-values ([(t _) (struct-info (first (append routes account-routes extra)))]) t)))
  (define (wrap r)
    (define h (route-handler r))
    (define open? (exempt-path? (route-path r)))
    (define (wrap-streaming result snapshot)
      (if (and (response? result) snapshot)
          (struct-copy response result
                       [output (lambda (out)
                                  (restore-snapshot snapshot
                                                    (lambda () ((response-output result) out))))])
          result))
    (make-route (route-method r) (route-segments r)
                (lambda (req . captured)
                  (parameterize ([current-http-request req])
                    (define id (request-account req))
                    (define ws (request-workspace req))
                    (if (or id open?)
                        (let* ([aid (or id default-account)]
                               ;; A session can point at a workspace the
                               ;; account left (or never joined): fall back
                               ;; to the account's first membership instead
                               ;; of refusing every route.
                               [effective-ws (or (and id (resolve-session-workspace aid ws)) ws)]
                               [ws-rec (find-workspace effective-ws)]
                               ;; Before the first claim there are no
                               ;; accounts and no workspaces: the owner's
                               ;; shell runs as the default account.
                               [member? (or (null? (accounts-load))
                                            (and ws-rec (workspace-member-role aid ws-rec)))]
                               [snapshot-box (box #f)]
                               [result
                                (if (and (not open?) (not member?))
                                    (error-response 403 "当前工作区已不可用" "not-a-member")
                                    (let ([token (request-session-token req)])
                                      ;; Persist the corrected workspace so
                                      ;; later reads report the fallback.
                                      (when (and token (not (equal? effective-ws ws)))
                                        (session-set-workspace! token effective-ws))
                                      (with-workspace aid effective-ws
                                        (lambda ()
                                          (define r (apply h req captured))
                                          (set-box! snapshot-box (account-snapshot aid effective-ws))
                                          r))))])
                          (wrap-streaming result (unbox snapshot-box)))
                        (error-response 401 "account required" "account-required"))))
                (route-permission r) (route-resource r) (route-schema r) (route-named-types r)))
  (append (map wrap routes) (map wrap account-routes) (map wrap extra)))
