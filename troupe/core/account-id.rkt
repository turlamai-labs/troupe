#lang racket/base

;; The account a piece of work runs for. Every per-account file is chosen
;; through this value (see accounts.rkt), and a server the chat starts is
;; told it through the environment so its tools read the same files.
;;
;; current-workspace-id names the workspace of that work: an account may
;; belong to several workspaces, and a session stays in one until it is
;; switched. The default workspace is where fresh sessions start.

(provide default-account
         default-workspace-id
         current-account
         current-workspace-id
         current-apps-file
         account-from-environment
         shell-token)

(define default-account "default")

(define default-workspace-id "default")

(define current-account (make-parameter default-account))

(define current-workspace-id (make-parameter default-workspace-id))

;; Where the application records live; one file per account workspace,
;; next to the roster. Kept here so accounts and apps can share the scope
;; snapshot without a module cycle.
(define current-apps-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "apps.json")))

;; The API token of the desktop shell's own WebView, set by main.rkt. A
;; request carrying it is the owner's window and never signs in; the
;; self-hosted server leaves this #f, so its browsers all sign in.
(define shell-token (make-parameter #f))

;; The account a command-line tool or MCP server works for: the one the
;; server named, or the default account of a single-owner installation.
(define (account-from-environment)
  (or (getenv "TROUPE_ACCOUNT") default-account))
