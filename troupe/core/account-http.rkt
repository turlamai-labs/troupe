#lang racket/base

;; Accounts over the transports. Every route runs for one account: the one
;; a session cookie (or X-Troupe-Session header) opens, or the default
;; account when nobody has signed in yet or the request comes from the
;; desktop shell itself. Once an installation has accounts, a browser
;; without a session gets 401 account-required until it signs in.
;; The sign-in routes are defined here and stay open.

(require glaze
         glaze/api-macros
         glaze/types
         (only-in racket/list first)
         (only-in racket/string string-join string-split string-trim)
         (only-in web-server/http/bindings request-headers)
         (only-in web-server/http/request-structs header)
         (only-in web-server/http/response-structs response response/full response? response-output)
         json
         "account-id.rkt"
         "accounts.rkt")
(require (only-in "accounts.rkt" session-account sessions-of-account session-close-by-id!
                  account-snapshot restore-snapshot
                  account-expired?))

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
  ;; A session of an expired account is not signed in: the protected
  ;; routes ask for sign-in again. The renewal route resolves the session
  ;; directly instead of going through this gate.
  (define account
    (or (and from-session (account-exists? from-session)
             (not (account-expired? from-session)) from-session)
        (and (or (native-request? req) (null? (accounts-load)))
             default-account)))
  ;; A request that a session carried counts as use of that session, so
  ;; the Devices page can say when it was last seen.
  (and account from-session (session-touch! token))
  account)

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
          'created (hash-ref a 'created 0) 'expires (hash-ref a 'expires #f)))

;; The account of the request, in the page's shape.
(define (me-value req)
  (define id (request-account req))
  (cond
    [(not id)
     ;; An expired session still identifies its account so the page can
     ;; say the service expired and offer a renewal code, instead of a
     ;; generic sign-in prompt.
     (define token (request-session-token req))
     (define sid (and token (session-account token)))
     (define a (and sid (account-record sid)))
     (if (and a (account-expired? sid))
         (hasheq 'ok #f 'error "license-expired" 'account (account->value a) 'expired #t)
         (hasheq 'ok #f 'error "account-required"))]
    [else
     (define a (or (account-record id) (hasheq 'id id 'name "Owner" 'role "admin" 'created 0)))
     (hasheq 'ok #t 'account (account->value a) 'claimed (not (null? (accounts-load))))]))

;; ---------- routes ----------------------------------------------------------------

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
      (define token (session-open! (hash-ref a 'name) password (request-device-name (current-http-request))))
      (json-response/status 200 (hasheq 'ok #t 'account (account->value a)) (list (session-cookie token)))])]

  [(POST "api/account/login" #:returns GValue)
   (account-login [name GString] [password GString])
   (define token (session-open! name password (request-device-name (current-http-request))))
   (if token
       (let ([a (account-record (session-account token))])
         (cond
           [(account-expired? (hash-ref a 'id))
            (error-response 403 "license expired; redeem a code to continue" "license-expired")]
           [else
            (json-response/status 200 (hasheq 'ok #t 'account (account->value a))
                                  (list (session-cookie token)
                                        (header #"X-Troupe-Session" (string->bytes/utf-8 token))))]))
       (error-response 401 "wrong name or password" "bad-credentials"))]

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
   (define admin (request-admin (current-http-request)))
   (cond
     [(not admin) (error-response 403 "admin only" "forbidden")]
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

  ;; The Devices page: the open sessions of the signed-in account, each
  ;; with the device it was opened on and when it was last used.
  [(POST "api/account/sessions" #:returns GValue)
   (account-sessions)
   (define req (current-http-request))
   (define token (request-session-token req))
   (define id (and token (session-account token)))
   (cond
     [id (hasheq 'ok #t 'sessions (sessions-of-account id token))]
     ;; The desktop window is the owner without a session: it is listed
     ;; as this device and never asked to sign in.
     [(native-request? req) (hasheq 'ok #t 'sessions (list (local-device-row)))]
     [else (error-response 401 "account required" "account-required")])]

  ;; Ends one session by the id the list shows. Ending the asking
  ;; session is allowed: the page then sees account-required and asks
  ;; for a sign-in again.
  [(POST "api/account/sessions/close" #:returns GValue)
   (account-sessions-close [id GString])
   (define req (current-http-request))
   (define token (request-session-token req))
   (define account (and token (session-account token)))
   (cond
     ;; The desktop window's own row is not a session; closing it is a no-op.
     [(and (not account) (native-request? req) (string=? id local-device-id))
      (hasheq 'ok #t 'sessions (list (local-device-row)))]
     [(not account) (error-response 401 "account required" "account-required")]
     [(not (session-close-by-id! account id)) (error-response 404 "no such session" "not-found")]
     [else (hasheq 'ok #t 'sessions (sessions-of-account account token))])]

  [(POST "api/accounts" #:returns GValue)
   (accounts)
   (if (request-admin (current-http-request))
       (hasheq 'ok #t 'accounts (accounts-value))
       (error-response 403 "admin only" "forbidden"))])

;; The admin's id when the request is signed in as the admin, else #f.
(define (request-admin req)
  (define id (request-account req))
  (and id
       (let ([a (account-record id)])
         (and a (string=? (hash-ref a 'role "member") "admin") id))))

(define (accounts-value)
  (map account->value (accounts-load)))

;; ---------- wrapping -----------------------------------------------------------------

;; Routes that work without a session: the shell's startup calls and the
;; sign-in routes.
(define open-paths
  (list "api/health" "api/app/meta" "api/engines" "api/account/me" "api/account/claim"
        "api/account/login" "api/account/logout"
        ;; redeem opens an account without a session; renew stays reachable
        ;; for a session whose account has expired.
        "api/license/redeem" "api/license/renew"))

(define (route-path r)
  (string-join (map (lambda (s) (if (param? s) ":param" s)) (route-segments r)) "/"))

;; Rebuilds every route so its handler runs under the request's account.
;; `extra` holds route tables from neighbouring modules (the license
;; routes), appended the same way account-routes are.
(define (wrap-routes-for-accounts routes [extra '()])
  (define make-route
    (struct-type-make-constructor (let-values ([(t _) (struct-info (first (append routes account-routes extra)))]) t)))
  (define (wrap r)
    (define h (route-handler r))
    (define open? (member (route-path r) open-paths))
    (define (wrap-streaming result snapshot)
      (if (response? result)
          (struct-copy response result
                       [output (lambda (out)
                                  (restore-snapshot snapshot
                                                    (lambda () ((response-output result) out))))])
          result))
    (make-route (route-method r) (route-segments r)
                (lambda (req . captured)
                  (parameterize ([current-http-request req])
                    (define id (request-account req))
                    (if (or id open?)
                        (let* ([aid (or id default-account)]
                               [snapshot-box (box #f)]
                               [result
                                (with-account aid
                                  (lambda ()
                                    (define r (apply h req captured))
                                    (set-box! snapshot-box (account-snapshot aid))
                                    r))])
                          (wrap-streaming result (unbox snapshot-box)))
                        (error-response 401 "account required" "account-required"))))
                (route-permission r) (route-resource r) (route-schema r) (route-named-types r)))
  (append (map wrap routes) (map wrap account-routes) (map wrap extra)))
