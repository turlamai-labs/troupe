#lang racket/base

;; troupe-cli — the command line over the operation table. It parses
;; nothing itself: keel/cli turns the table into --help, argument
;; checking, JSON output and exit codes (0 ok, 1 operation failed, 2
;; command line wrong). No interface runtime is loaded.

(require keel/cli
         racket/system
         "../troupe/core/accounts.rkt"
         "../troupe/core/account-id.rkt"
         "../troupe/core/ops.rkt"
         "../troupe/core/version.rkt")

(provide troupe-cli-main)

;; The account is TROUPE_ACCOUNT, or the default account of a single-owner
;; installation; every file the operations touch is the account's.
(define (troupe-cli-main [argv (current-command-line-arguments)])
  (with-account (account-from-environment)
    (lambda ()
      (operations-cli troupe-operations argv
                      #:program "troupe-cli"
                      #:version app-version))))

(module+ main
  (exit (troupe-cli-main)))
