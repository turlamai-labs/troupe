#lang racket/base

;; Accounts: the sign-in routes over HTTP on a fresh installation, the
;; registry, sessions, isolation between accounts, and the move of a
;; layout from before accounts. Everything runs under temporary
;; installation roots.

(require json
         racket/file
         racket/port
         racket/string
         racket/tcp
         rackunit
         "../troupe/core/accounts.rkt"
         (only-in "../troupe/core/account-id.rkt" shell-token)
         (prefix-in agents: "../troupe/core/agents.rkt")
         (only-in "../troupe/core/ops.rkt" agents-now)
         (only-in "../troupe/core/history.rkt" current-history-dir)
         (only-in "../troupe/core/settings.rkt" current-settings-file)
         "../server.rkt")

(define root (make-temporary-file "troupe-accounts-test~a" 'directory))

;; A layout from before accounts: files at the root move into the default
;; account; a file already in the account's directory wins.
(let ([legacy (make-temporary-file "troupe-accounts-legacy~a" 'directory)])
  (parameterize ([troupe-root legacy])
    (call-with-output-file (build-path legacy "agents.json") (lambda (o) (display "{}" o)))
    (call-with-output-file (build-path legacy "settings.json") (lambda (o) (display "{}" o)))
    (make-directory* (build-path legacy "accounts" "default"))
    (call-with-output-file (build-path legacy "accounts" "default" "agents.json") (lambda (o) (display "{\"kept\":true}" o)))
    (define moved (migrate-legacy-layout!))
    (check-not-false (member "settings.json" moved))
    (check-false (member "agents.json" moved))
    (check-false (file-exists? (build-path legacy "settings.json")))
    (check-equal? (file->string (build-path legacy "accounts" "default" "workspaces" "default" "agents.json")) "{\"kept\":true}"))
  (delete-directory/files legacy))

(define port 8793)

;; One raw HTTP request. `session` is the Troupe session token, sent both
;; as the cookie a browser would have and as the header a client without
;; a cookie jar sends; either alone is accepted by the server.
(define (request method path body [session #f] [header? #f] [ua "Mozilla/5.0 (iPhone) Safari/605"])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (define cookie (string-append "glaze_token=" glaze-token (if (and session (not header?)) (string-append "; troupe_session=" session) "")))
  (define extra (if (and session header?) (format "X-Troupe-Session: ~a\r\n" session) ""))
  (write-bytes
   (string->bytes/utf-8
    (format "~a ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nUser-Agent: ~a\r\nContent-Type: application/json; charset=utf-8\r\nCookie: ~a\r\n~aContent-Length: ~a\r\n\r\n"
            method path ua cookie extra (bytes-length payload)))
   out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (define status (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))
  (define body-json (with-handlers ([exn:fail? (lambda (_) #f)])
                      (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text)))))
  (define set-cookie (and (regexp-match #px"Set-Cookie: ([^\r]+)" text)
                          (cadr (regexp-match #px"Set-Cookie: ([^\r]+)" text))))
  (values status body-json set-cookie))

(define glaze-token #f)

(with-handlers ([exn:fail? (lambda (e) (with-handlers ([exn:fail? void]) (delete-directory/files root)) (raise e))])
  (parameterize ([troupe-root root])
    (define-values (url shutdown) (troupe-serve! #:port port))
    (set! glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))

    ;; A fresh installation has no accounts: the shell's calls work
    ;; without a session, and the owner claims the installation once.
    (define-values (s0 b0 ignore-s0) (request "POST" "/api/account/me" (hash)))
    (check-equal? s0 "200")
    (check-false (hash-ref b0 'claimed))
    (define-values (s1 b1 c1) (request "POST" "/api/account/claim" (hash 'name "吉人" 'password "admin-password-1")))
    (check-equal? s1 "200")
    (check-equal? (hash-ref (hash-ref b1 'account) 'id) "default")
    (check-equal? (hash-ref (hash-ref b1 'account) 'role) "admin")
    (define admin-session (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" c1)))
    (define-values (s2 ignore-s2 ignore2-s2) (request "POST" "/api/account/claim" (hash 'name "Mallory" 'password "mallory-pass-1")))
    (check-equal? s2 "409")

    ;; With an account present, a browser without a session is asked to
    ;; sign in; the shell's startup calls stay open.
    (define-values (s3 b3 ignore-s3) (request "POST" "/api/agents" (hash)))
    (check-equal? s3 "401")
    (check-equal? (hash-ref b3 'code) "account-required")
    (define-values (s4 b4 ignore-s4) (request "GET" "/api/health" #f))
    (check-equal? s4 "200")
    (check-equal? (hash-ref b4 'ok) #t)

    ;; The desktop shell's own window carries the API token main.rkt gave
    ;; it and is the owner: it never signs in. A server started without
    ;; that role (the self-hosted one) asks every browser to sign in.
    (define shell-port 8794)
    (define-values (shell-url shell-shutdown)
      (parameterize ([shell-token "desktop-secret-1"])
        (troupe-serve! #:port shell-port #:token "desktop-secret-1")))
    (void shell-url)
    (define-values (i1 o1) (tcp-connect "127.0.0.1" shell-port))
    (write-bytes #"POST /api/agents HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nCookie: glaze_token=desktop-secret-1\r\nContent-Length: 2\r\n\r\n{}" o1)
    (close-output-port o1)
    (define shell-reply (port->string i1))
    (close-input-port i1)
    (check-true (string-prefix? shell-reply "HTTP/1.1 200"))
    (shell-shutdown)

    ;; The admin invites members; the first password is theirs to change
    ;; later. A name without latin letters still gets a usable id.
    (define-values (s5 b5 ignore-s5) (request "POST" "/api/accounts/create" (hash 'name "Alice" 'password "alice-password-1") admin-session #t))
    (check-equal? s5 "200")
    (define-values (s6 ignore-s6 ignore2-s6) (request "POST" "/api/accounts/create" (hash 'name "Eve" 'password "short") admin-session #t))
    (check-equal? s6 "400")
    (define alice (account-create! "Alice" "another-pass-1"))
    (check-equal? (hash-ref alice 'id) "alice-2")
    (check-equal? (hash-ref alice 'role) "member")
    (define 王 (account-create! "王五" "wang-password-1"))
    (check-equal? (hash-ref 王 'id) "account")
    (define-values (s7 b7 ignore-s7) (request "POST" "/api/accounts" (hash) admin-session #t))
    (check-equal? s7 "200")
    (check-equal? (length (hash-ref b7 'accounts)) 4)

    ;; Sessions: the right password opens one, a wrong one does not; the
    ;; stored token is a hash; a closed session is gone.
    (define token (session-open! "Alice" "alice-password-1"))
    (check-true (string? token))
    (check-equal? (session-account token) "alice")
    (check-false (session-open! "Alice" "wrong"))
    (check-false (string-contains? (file->string (build-path root "sessions.json")) token))
    (define-values (s8 ignore-s8 ignore2-s8) (request "POST" "/api/account/login" (hash 'name "Alice" 'password "wrong")))
    (check-equal? s8 "401")
    (define-values (s9 b9 c9) (request "POST" "/api/account/login" (hash 'name "Alice" 'password "alice-password-1")))
    (check-equal? s9 "200")
    (check-equal? (hash-ref (hash-ref b9 'account) 'id) "alice")
    (define alice-session (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" c9)))

    ;; The cookie opens the routes under that account; a client without
    ;; a cookie jar sends the token as a header instead.
    (define-values (s10 b10 ignore-s10) (request "POST" "/api/account/me" (hash) alice-session))
    (check-equal? s10 "200")
    (check-equal? (hash-ref (hash-ref b10 'account) 'id) "alice")
    (define-values (s11 b11 ignore-s11) (request "POST" "/api/settings" (hash) alice-session #t))
    (check-equal? s11 "200")
    (check-true (hash-ref b11 'ok))

    ;; A member does not manage accounts; the admin does.
    (define-values (s12 ignore-s12 ignore2-s12) (request "POST" "/api/accounts" (hash) alice-session #t))
    (check-equal? s12 "403")
    (define-values (s13 ignore-s13 ignore2-s13) (request "POST" "/api/accounts/create" (hash 'name "Bob" 'password "bob-password-1") alice-session #t))
    (check-equal? s13 "403")

    ;; The Devices page lists the signed-in account's sessions with the
    ;; device each was opened on; a session ends by its id, and only for
    ;; the account that owns it.
    (define-values (d1 db1 ignore-d1) (request "POST" "/api/account/sessions" (hash) alice-session))
    (check-equal? d1 "200")
    (define listed (hash-ref db1 'sessions))
    (check-equal? (length listed) 2)
    (check-equal? (hash-ref (car listed) 'device) "Safari on iPhone")
    (check-true (hash-ref (car listed) 'current))
    ;; The session to end is the one opened directly above, not the one
    ;; the later checks still sign in with.
    (define sid (hash-ref (for/first ([x (in-list listed)] #:unless (hash-ref x 'current #f)) x) 'id))
    (check-false (string-contains? (jsexpr->string db1) alice-session))
    ;; A second sign-in from the same device reuses that session instead of
    ;; adding a new one; the token comes back unchanged.
    (define-values (d2 db2 dc2) (request "POST" "/api/account/login" (hash 'name "Alice" 'password "alice-password-1")))
    (define alice-second (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" dc2)))
    (check-equal? alice-second alice-session)
    (define-values (d3 db3 ignore-d3) (request "POST" "/api/account/sessions" (hash) alice-second))
    (check-equal? (length (hash-ref db3 'sessions)) 2)
    ;; A node UA is a separate device: its sign-in keeps its own session.
    (define-values (d2b _db2b dc2b) (request "POST" "/api/account/login" (hash 'name "Alice" 'password "alice-password-1")
                                            #f #f "troupe-node/Windows"))
    (define alice-node (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" dc2b)))
    (check-not-equal? alice-node alice-session)
    (define-values (d3b db3b ignore-d3b) (request "POST" "/api/account/sessions" (hash) alice-node))
    (check-equal? (length (hash-ref db3b 'sessions)) 3)
    (define node-session
      (for/or ([s (in-list (hash-ref db3b 'sessions))])
        (and (string-prefix? (hash-ref s 'device "") "Troupe node") s)))
    (check-equal? (hash-ref node-session 'device) "Troupe node on Windows")
    ;; An admin may end another account's session; a member may not. The
    ;; signed-out session stays on file flagged offline, so closing it
    ;; again is a no-op rather than a 404.
    (define-values (d4 db4 ignore-d4) (request "POST" "/api/account/sessions/close" (hash 'id sid) admin-session #t))
    (check-equal? d4 "200")
    (define-values (d5 db5 ignore-d5) (request "POST" "/api/account/sessions/close" (hash 'id sid) alice-second))
    (check-equal? d5 "200")
    (define-values (d6 db6 ignore-d6) (request "POST" "/api/account/me" (hash) token))
    (check-equal? (hash-ref db6 'error) "account-required")
    (define-values (d7 ignore-d7 ignore2-d7) (request "POST" "/api/account/sessions" (hash)))
    (check-equal? d7 "401")

    ;; Every file of one account lives in its directory and is not the
    ;; other account's; the owner's is the default directory.
    (with-account "alice"
      (lambda ()
        (check-equal? (agents:current-agents-file) (build-path root "accounts" "alice" "workspaces" "default" "agents.json"))
        (check-equal? (current-history-dir) (build-path root "accounts" "alice" "workspaces" "default" "work"))
        (check-equal? (current-settings-file) (build-path root "accounts" "alice" "workspaces" "default" "settings.json"))))
    (with-account default-account
      (lambda ()
        (check-equal? (agents:current-agents-file) (build-path root "accounts" "default" "workspaces" "default" "agents.json"))))

    ;; A member changes their own password: the old one is required, the
    ;; sessions end, and the response carries a fresh cookie.
    (define-values (s14 ignore-s14 ignore2-s14) (request "POST" "/api/account/password" (hash 'oldPassword "wrong" 'newPassword "alice-password-2") alice-session #t))
    (check-equal? s14 "403")
    (define-values (s15 ignore-s15 c15) (request "POST" "/api/account/password" (hash 'oldPassword "alice-password-1" 'newPassword "alice-password-2") alice-session #t))
    (check-equal? s15 "200")
    (check-false (session-account alice-session))
    (define alice-session-2 (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" c15)))
    (check-equal? (session-account alice-session-2) "alice")

    ;; The admin resets a member's password and ends their sessions; the
    ;; admin account itself cannot be removed, a member can.
    (define bob (account-create! "Bob" "bob-password-1"))
    (define bob-session (session-open! "Bob" "bob-password-1"))
    (define-values (s16 ignore-s16 ignore2-s16) (request "POST" "/api/accounts/password" (hash 'id "bob" 'password "bob-password-2") admin-session #t))
    (check-equal? s16 "200")
    (check-false (session-account bob-session))
    (check-not-false (session-open! "Bob" "bob-password-2"))
    (define-values (s17 ignore-s17 ignore2-s17) (request "POST" "/api/accounts/remove" (hash 'id default-account) admin-session #t))
    (check-equal? s17 "400")
    (define-values (s18 ignore-s18 ignore2-s18) (request "POST" "/api/accounts/remove" (hash 'id "bob") admin-session #t))
    (check-equal? s18 "200")
    (check-false (session-open! "Bob" "bob-password-2"))

    ;; Removing an account drops the workspaces it owned alone; a shared
    ;; workspace keeps its other members.
    (define carol (account-create! "Carol" "carol-password-1"))
    (define carol-ws (workspace-create! "carol" "Carol space"))
    (define carol-shared (workspace-create! "carol" "Shared space"))
    (workspace-add-member! (hash-ref carol-shared 'id) default-account "member")
    (account-remove! "carol")
    (check-false (find-workspace (hash-ref carol-ws 'id)))
    (check-pred hash? (find-workspace (hash-ref carol-shared 'id)))
    (check-pred hash? (find-workspace "default"))

    ;; Signing out ends the session and clears the cookie.
    (define-values (s19 ignore-s19 c19) (request "POST" "/api/account/logout" (hash) alice-session-2))
    (check-equal? s19 "200")
    (check-true (string-contains? c19 "Max-Age=0"))
    (check-false (session-account alice-session-2))
    (define-values (s20 ignore-s20 ignore2-s20) (request "POST" "/api/agents" (hash) alice-session-2 #t))
    (check-equal? s20 "401")

    ;; A signed-out session stays on file flagged offline; its token is
    ;; rejected until the session is reopened, and reopening restores it.
    (define-values (r1 rb1 rc1) (request "POST" "/api/account/login" (hash 'name "Alice" 'password "alice-password-2")
                                         #f #f "Troupe-test/1"))
    (check-equal? r1 "200")
    (define reopen-token (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" rc1)))
    (define-values (r2 rb2 ignore-r2) (request "POST" "/api/account/sessions" (hash) reopen-token))
    (check-equal? r2 "200")
    (define reopen-row (for/or ([x (in-list (hash-ref rb2 'sessions))]
                                #:when (hash-ref x 'current #f)) x))
    (check-not-false reopen-row)
    (define reopen-id (hash-ref reopen-row 'id))
    (check-false (hash-ref reopen-row 'offline #f))

    ;; Sign the test device out: the row still lists, marked offline, and
    ;; its token stops working.
    (define-values (r3 rb3 ignore-r3) (request "POST" "/api/account/sessions/close" (hash 'id reopen-id) reopen-token))
    (check-equal? r3 "200")
    (define-values (r4 rb4 ignore-r4) (request "POST" "/api/account/sessions" (hash) admin-session #t))
    (define offline-row (for/or ([x (in-list (hash-ref rb4 'sessions))]
                                 #:when (string-prefix? (hash-ref x 'id "") reopen-id)) x))
    (check-not-false offline-row)
    (check-true (hash-ref offline-row 'offline #f))
    (define-values (r5 rb5 ignore-r5) (request "POST" "/api/agents" (hash) reopen-token #t))
    (check-equal? r5 "401")
    (check-equal? (hash-ref rb5 'code) "account-required")

    ;; Reopen (the admin restores the signed-out device): the row is
    ;; active again and its token works.
    (define-values (r6 rb6 ignore-r6) (request "POST" "/api/account/sessions/reopen" (hash 'id reopen-id) admin-session #t))
    (check-equal? r6 "200")
    (check-equal? (hash-ref (hash-ref rb6 'session) 'id) reopen-id)
    (check-false (hash-ref (hash-ref rb6 'session) 'offline #f))
    (define-values (r7 rb7 ignore-r7) (request "POST" "/api/agents" (hash) reopen-token #t))
    (check-equal? r7 "200")

    ;; An unknown session id answers 404 not-found; a member cannot reopen
    ;; another account's session.
    (define-values (r8 rb8 ignore-r8) (request "POST" "/api/account/sessions/reopen" (hash 'id "n_missing") admin-session #t))
    (check-equal? r8 "404")
    (check-equal? (hash-ref rb8 'code) "not-found")
    (define-values (a1 ab1 ignore-a1) (request "POST" "/api/account/sessions" (hash) admin-session #t))
    (define admin-row (for/or ([x (in-list (hash-ref ab1 'sessions))] #:when (hash-ref x 'current #f)) x))
    (define-values (a2 ab2 ignore-a2) (request "POST" "/api/account/sessions/reopen" (hash 'id (hash-ref admin-row 'id)) reopen-token))
    (check-equal? a2 "403")

    ;; Each account's roster comes from its own file: an agent stored for one
;; account is seen by that account only, and the default account's file
;; does not leak into it.
(with-account "carol"
  (lambda ()
    (agents:save-agents! (list (agents:agent "carol-agent" "Carol" "claude-code" "default" 'idle "" "" #f)))
    (check-true (for/or ([m (in-list (agents-now))]) (string=? (agents:agent-id m) "carol-agent")))))
(with-account default-account
  (lambda ()
    (check-false (for/or ([m (in-list (agents-now))]) (string=? (agents:agent-id m) "carol-agent")))))

    ;; A freshly registered account lands in its own workspace: a second
    ;; sign-in does not fall back to the default workspace, and its roster
    ;; route answers 200.
    (define-values (m1 mb1 ignore-m1) (request "POST" "/api/platform/registration-mode" (hash 'mode "open") admin-session #t))
    (check-equal? m1 "200")
    (define-values (g1 gb1 gc1) (request "POST" "/api/account/register" (hash 'name "Rookie" 'password "rookie-pass-123")))
    (check-equal? g1 "200")
    (define rookie-ws (hash-ref (hash-ref gb1 'workspace) 'id))
    (define-values (g2 gb2 gc2) (request "POST" "/api/account/login" (hash 'name "Rookie" 'password "rookie-pass-123")
                                          #f #f "Troupe-test/2"))
    (check-equal? g2 "200")
    (define rookie-token (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" gc2)))
    (define-values (g3 gb3 ignore-g3) (request "POST" "/api/workspaces" (hash) rookie-token))
    (check-equal? g3 "200")
    (check-equal? (hash-ref gb3 'current) rookie-ws)
    (check-not-equal? (hash-ref gb3 'current) "default")
    (define-values (g4 gb4 ignore-g4) (request "POST" "/api/agents" (hash) rookie-token #t))
    (check-equal? g4 "200")

    ;; A plan whose deadline has passed reports expired at read time,
    ;; without restarting the server.
    (define past (- (current-seconds) 60))
    (define-values (p1 pb1 ignore-p1) (request "POST" "/api/platform/workspaces/plan"
                                               (hash 'id "default" 'seats 0 'nodes 0 'expiresAt past)
                                               admin-session #t))
    (check-equal? p1 "200")
    (define-values (p2 pb2 ignore-p2) (request "POST" "/api/account/me" (hash) admin-session #t))
    (check-equal? (hash-ref (hash-ref pb2 'workspacePlan) 'expired) #t)

(shutdown))
  (delete-directory/files root))
