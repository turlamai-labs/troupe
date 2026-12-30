#lang racket/base

;; Migration from the production single-account layout into the per-workspace
;; layout: existing files move under accounts/<id>/workspaces/default/,
;; nothing is lost, the move is idempotent, and the default workspace is
;; owned by the admin account.

(require json
         racket/file
         rackunit
         "../troupe/core/accounts.rkt")

(define root (make-temporary-file "troupe-migration~a" 'directory))

;; Reproduce the production layout: one admin account `default`, its roster,
;; an agent memory directory, a conversation directory, settings, and a
;; root-level nodes.json with one node.
(make-directory* (build-path root "accounts" "default" "agents" "agent1"))
(make-directory* (build-path root "accounts" "default" "work" "convo1"))

(call-with-output-file (build-path root "accounts" "default" "agents.json")
  (lambda (o) (display "{\"agents\":[{\"id\":\"agent1\"}]}" o)))
(call-with-output-file (build-path root "accounts" "default" "agents" "agent1" "memory.md")
  (lambda (o) (display "memory" o)))
(call-with-output-file (build-path root "accounts" "default" "work" "convo1" "history.jsonl")
  (lambda (o) (display "line1\n" o)))
(call-with-output-file (build-path root "accounts" "default" "settings.json")
  (lambda (o) (display "{}" o)))
(call-with-output-file (build-path root "accounts.json")
  (lambda (o) (display "{\"accounts\":[{\"id\":\"default\",\"name\":\"吉人\",\"role\":\"admin\"}]}" o)))
(call-with-output-file (build-path root "nodes.json")
  (lambda (o) (display "{\"n_x\":{\"nodeId\":\"n_x\",\"account\":\"default\",\"name\":\"DESKTOP-9\"}}" o)))

;; A startup path may create the workspace directory before the migration
;; runs (seen on the first production start); the items must still move.
(make-directory* (build-path root "accounts" "default" "workspaces" "default"))

(parameterize ([troupe-root root])
  (migrate-legacy-layout!))

(define ws-dir (build-path root "accounts" "default" "workspaces" "default"))

;; Roster, agent memory and conversation landed in the default workspace.
(check-equal? (file->string (build-path ws-dir "agents.json")) "{\"agents\":[{\"id\":\"agent1\"}]}")
(check-equal? (file->string (build-path ws-dir "agents" "agent1" "memory.md")) "memory")
(check-equal? (file->string (build-path ws-dir "work" "convo1" "history.jsonl")) "line1\n")
(check-equal? (file->string (build-path ws-dir "settings.json")) "{}")

;; The legacy per-account items are gone from the account root.
(check-false (file-exists? (build-path root "accounts" "default" "agents.json")))
(check-false (directory-exists? (build-path root "accounts" "default" "work")))
(check-false (directory-exists? (build-path root "accounts" "default" "agents")))

;; Idempotent: a second run leaves everything in place and does not lose data.
(parameterize ([troupe-root root])
  (migrate-legacy-layout!))
(check-equal? (file->string (build-path ws-dir "agents.json")) "{\"agents\":[{\"id\":\"agent1\"}]}")
(check-equal? (file->string (build-path ws-dir "agents" "agent1" "memory.md")) "memory")

;; The default workspace exists, owned by the admin account.
(define workspaces (parameterize ([troupe-root root]) (workspaces-load)))
(define default-ws
  (for/or ([w (in-list workspaces)] #:when (equal? (hash-ref w 'id "") "default")) w))
(check-not-false default-ws)
(check-equal? (hash-ref default-ws 'owner "") "default")
(check-equal? (workspace-member-role "default" default-ws) "owner")

;; The root nodes.json is untouched: the single node still loads.
(define nodes (string->jsexpr (file->string (build-path root "nodes.json"))))
(check-not-false (hash-ref nodes 'n_x #f))

(delete-directory/files root)
