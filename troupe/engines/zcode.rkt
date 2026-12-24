#lang racket/base

;; ZCode has no ACP mode: it runs one prompt per process (zcode -p) and
;; prints one JSON object with the reply and the session id to resume.
;; This module finds the CLI that ships with the desktop app, the
;; provider config it needs, and turns that into a launch command.

(provide zcode-command
         zcode-env
         zcode-mode
         zcode-version-command)

(require racket/file
         racket/path)

;; Read-only by default: the owner has not granted ZCode edits. A
;; headless process has no channel for permission questions, so it may
;; only run in a mode the owner chose for the member.
(define zcode-mode (make-parameter "plan"))

;; The CLI bundled with the desktop app; ZCODE_CLI points at another copy.
(define (zcode-cli-path)
  (or (let ([custom (getenv "ZCODE_CLI")]) (and custom (file-exists? custom) custom))
      (for/first ([p (in-list (list (build-path (or (getenv "LOCALAPPDATA") (find-system-path 'home-dir))
                                                "Programs" "ZCode" "resources" "glm" "zcode.cjs")
                                  (build-path "/Applications/ZCode.app/Contents" "Resources" "glm" "zcode.cjs")
                                  (build-path (find-system-path 'home-dir) ".local" "share" "zcode" "glm" "zcode.cjs")))]
                  #:when (file-exists? p))
        (path->string p))))

;; The desktop app passes its provider config to the CLI by environment;
;; without it the CLI stops before the first request.
(define (zcode-env)
  (define cli (zcode-cli-path))
  (define provider (and cli (build-path (path-only cli) ".." "config" "provider" "zcode-builtin.json")))
  (if (and provider (file-exists? provider))
      (list (cons "ZCODE_BUILTIN_PROVIDER_CONFIG_FILE" (path->string (simplify-path provider))))
      '()))

;; The launch command, or #f when ZCode (or the node it runs on) is not
;; installed here.
(define (zcode-command)
  (define cli (zcode-cli-path))
  (define node (find-executable-path "node"))
  (and cli node (list (path->string node) cli)))

;; The command that prints the ZCode version, or #f.
(define (zcode-version-command)
  (define cmd (zcode-command))
  (and cmd (append cmd (list "version"))))
