#lang racket/base

;; Workspaces: the registry, role checks, switching, the membership guard,
;; member management, and per-workspace roster isolation. Everything runs
;; over HTTP on a fresh temporary installation root.

(require json
         racket/file
         racket/list
         racket/port
         racket/string
         racket/tcp
         rackunit
         "../troupe/core/accounts.rkt"
         (only-in "../troupe/core/history.rkt" current-history-dir history-conversations)
         "../server.rkt")

(define port 8861)
(define root (make-temporary-file "troupe-ws-test~a" 'directory))

(define glaze-token #f)

(define (request method path body [session #f])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (define cookie (string-append "glaze_token=" glaze-token
                                (if session (string-append "; troupe_session=" session) "")))
  (define extra (if session (format "X-Troupe-Session: ~a\r\n" session) ""))
  (write-bytes
   (string->bytes/utf-8
    (format "~a ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nUser-Agent: Mozilla/5.0\r\nContent-Type: application/json; charset=utf-8\r\nCookie: ~a\r\n~aContent-Length: ~a\r\n\r\n"
            method path cookie extra (bytes-length payload)))
   out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (define status (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))
  (define body-json (with-handlers ([exn:fail? (lambda (_) #f)])
                      (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text)))))
  (values status body-json text))

(define (post path body [session #f])
  (define-values (s j _t) (request "POST" path body session))
  (values s j))

(define (login name password)
  (define-values (s j text) (request "POST" "/api/account/login" (hash 'name name 'password password)))
  (and (= (string->number s) 200)
       (or (for/or ([m (in-list (regexp-match* #px"troupe_session=([0-9a-f]+)" text))])
             (cadr (regexp-match #px"=([0-9a-f]+)" m)))
           #f)))

(with-handlers ([exn:fail? (lambda (e) (with-handlers ([exn:fail? void]) (delete-directory/files root)) (raise e))])
  (parameterize ([troupe-root root])
    (define-values (url shutdown) (troupe-serve! #:port port))
    (set! glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))

    ;; Claim the installation: the admin owns the default workspace.
    (define-values (claim-s claim-j) (post "/api/account/claim" (hash 'name "主人" 'password "owner-pass-123")))
    (check-equal? claim-s "200")
    (define admin (login "主人" "owner-pass-123"))
    (check-true (non-empty-string? admin))

    ;; Invite two members; both land in the default workspace.
    (define-values (c1 c1j) (post "/api/accounts/create" (hash 'name "Alice" 'password "alice-pass-123") admin))
    (check-equal? c1 "200")
    (define-values (c2 c2j) (post "/api/accounts/create" (hash 'name "Bob" 'password "bob-pass-123") admin))
    (check-equal? c2 "200")
    (define alice (login "Alice" "alice-pass-123"))
    (define bob (login "Bob" "bob-pass-123"))

    ;; The workspaces list: admin sees the member list; a plain member sees
    ;; only the count.
    (define-values (ws-s ws-j) (post "/api/workspaces" (hash) admin))
    (check-equal? ws-s "200")
    (check-equal? (hash-ref ws-j 'current) "default")
    (define admin-default (first (hash-ref ws-j 'workspaces)))
    (check-equal? (hash-ref admin-default 'id) "default")
    (check-equal? (hash-ref admin-default 'role) "owner")
    (check-true (list? (hash-ref admin-default 'members)))
    (check-equal? (length (hash-ref admin-default 'members)) 3)

    (define-values (aw-s aw-j) (post "/api/workspaces" (hash) alice))
    (check-equal? aw-s "200")
    (define alice-default (first (hash-ref aw-j 'workspaces)))
    (check-equal? (hash-ref alice-default 'role) "member")
    (check-equal? (hash-ref alice-default 'memberCount) 3)
    (check-false (hash-ref alice-default 'members #f))

    ;; me carries the current workspace and the switcher list.
    (define-values (me-s me-j) (post "/api/account/me" (hash) alice))
    (check-equal? me-s "200")
    (check-equal? (hash-ref me-j 'workspace) "default")
    (check-equal? (length (hash-ref me-j 'workspaces)) 1)

    ;; A member cannot create a workspace; the admin (owner of the current
    ;; workspace) can, and becomes the new workspace's owner.
    (define-values (deny-s deny-j) (post "/api/workspaces/create" (hash 'name "项目组") alice))
    (check-equal? deny-s "403")
    (define-values (create-s create-j) (post "/api/workspaces/create" (hash 'name "项目组") admin))
    (check-equal? create-s "200")
    (define project (hash-ref create-j 'workspace))
    (define project-id (hash-ref project 'id))
    (check-equal? (hash-ref project 'role) "owner")
    (check-equal? (length (hash-ref project 'members)) 1)

    ;; Switching to a workspace the account does not belong to is refused.
    (define-values (sw-deny-s sw-deny-j) (post "/api/workspaces/switch" (hash 'id project-id) alice))
    (check-equal? sw-deny-s "403")
    (check-equal? (hash-ref sw-deny-j 'code) "not-a-member")

    ;; Members list is owner/admin only.
    (define-values (ml-deny-s ml-deny-j) (post "/api/workspaces/members" (hash 'id "default") alice))
    (check-equal? ml-deny-s "403")
    (define-values (ml-s ml-j) (post "/api/workspaces/members" (hash 'id "default") admin))
    (check-equal? ml-s "200")
    (check-equal? (length (hash-ref ml-j 'members)) 3)

    ;; Add Alice to the project as a member; then she can switch to it.
    (define-values (add-s add-j) (post "/api/workspaces/members/add"
                                       (hash 'id project-id 'account "Alice" 'role "member") admin))
    (check-equal? add-s "200")
    (check-true (for/or ([m (in-list (hash-ref add-j 'members))])
                  (string=? (hash-ref m 'account) "alice")))
    (define-values (sw-s sw-j) (post "/api/workspaces/switch" (hash 'id project-id) alice))
    (check-equal? sw-s "200")
    (check-equal? (hash-ref sw-j 'current) project-id)

    ;; An admin can promote Alice; the owner role cannot be assigned here.
    (define-values (promo-s promo-j) (post "/api/workspaces/members/add"
                                          (hash 'id project-id 'account "Alice" 'role "admin") admin))
    (check-equal? promo-s "200")
    (check-equal? (hash-ref (for/or ([m (in-list (hash-ref promo-j 'members))]
                                      #:when (string=? (hash-ref m 'account) "alice")) m)
                             'role) "admin")

    ;; Removing the last owner is refused.
    (define-values (rm-owner-s rm-owner-j)
      (post "/api/workspaces/members/remove" (hash 'id "default" 'account "default") admin))
    (check-equal? rm-owner-s "400")
    (check-equal? (hash-ref rm-owner-j 'code) "last-owner")

    ;; Roster isolation: an agent created in the project workspace is not
    ;; visible back in the default workspace.
    (define-values (agent-s agent-j)
      (post "/api/agents/create" (hash 'fields (hash 'name "项目代理" 'engine "doubao")) alice))
    (check-equal? agent-s "200")
    (define-values (proj-agents-s proj-agents-j) (post "/api/agents" (hash) alice))
    (check-true (for/or ([a (in-list (hash-ref proj-agents-j 'agents '()))])
                  (string=? (hash-ref a 'name "") "项目代理")))
    (define-values (sw-back-s sw-back-j) (post "/api/workspaces/switch" (hash 'id "default") alice))
    (check-equal? sw-back-s "200")
    (define-values (default-agents-s default-agents-j) (post "/api/agents" (hash) alice))
    (check-false (for/or ([a (in-list (hash-ref default-agents-j 'agents '()))])
                   (string=? (hash-ref a 'name "") "项目代理")))

    ;; Workspace global instructions: the admin writes them; the list carries
    ;; the text back; a plain member cannot change it; over 64 KB is refused.
    (define global-text "全局规则：提交信息用英文；改动写进 CHANGELOG。")
    (define-values (wi-s wi-j) (post "/api/workspaces/instructions" (hash 'text global-text) admin))
    (check-equal? wi-s "200")
    (check-equal? (hash-ref wi-j 'instructions) global-text)

    (define-values (wi-list-s wi-list-j) (post "/api/workspaces" (hash) admin))
    (check-equal? wi-list-s "200")
    (check-equal? (hash-ref wi-list-j 'instructions) global-text)

    (define-values (wi-deny-s wi-deny-j) (post "/api/workspaces/instructions" (hash 'text "hijack") alice))
    (check-equal? wi-deny-s "403")
    (check-equal? (hash-ref wi-deny-j 'code) "forbidden")

    (define-values (wi-big-s wi-big-j)
      (post "/api/workspaces/instructions" (hash 'text (make-string (+ (* 64 1024) 1) #\a)) admin))
    (check-equal? wi-big-s "400")
    (check-equal? (hash-ref wi-big-j 'code) "too-long")

    ;; Conversation isolation: a conversation in the project workspace is
    ;; absent back in the default workspace.
    (with-workspace "alice" project-id
      (lambda ()
        (define d (build-path (current-history-dir) "conv-project"))
        (make-directory* d)
        (call-with-output-file (build-path d "history.jsonl")
          (lambda (o) (display "{}" o)))))
    (with-workspace "alice" "default"
      (lambda ()
        (check-false (member "conv-project" (history-conversations)))))
    (with-workspace "alice" project-id
      (lambda ()
        (check-not-false (member "conv-project" (history-conversations)))))

    ;; After Alice is removed from the project, her session still points
    ;; there: the request scope falls back to her remaining workspace
    ;; instead of refusing every route.
    (define-values (to-proj-s to-proj-j) (post "/api/workspaces/switch" (hash 'id project-id) alice))
    (check-equal? to-proj-s "200")
    (define-values (rm-s rm-j) (post "/api/workspaces/members/remove" (hash 'id project-id 'account "Alice") admin))
    (check-equal? rm-s "200")
    (define-values (guard-s guard-j) (post "/api/agents" (hash) alice))
    (check-equal? guard-s "200")
    ;; The session reports the fallback workspace.
    (define-values (ws-still-s ws-still-j) (post "/api/workspaces" (hash) alice))
    (check-equal? ws-still-s "200")
    (check-equal? (hash-ref ws-still-j 'current) "default")

    ;; Bob was never added to the project; his view of it stays hidden.
    (define-values (bob-ws-s bob-ws-j) (post "/api/workspaces" (hash) bob))
    (check-equal? bob-ws-s "200")
    (check-false (for/or ([w (in-list (hash-ref bob-ws-j 'workspaces))])
                   (string=? (hash-ref w 'id) project-id)))

    (shutdown))

  (delete-directory/files root))
