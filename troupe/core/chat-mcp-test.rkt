#lang racket/base

;; Troupe's own MCP server spec follows the layout it runs from: a
;; source tree starts the console Racket on app/mcp.rkt, an installed
;; bundle (no Racket next to the app) starts the troupe-mcp companion.
;; Both the command and any argument must exist, or the engine fails
;; session/new with HELPER_UNAVAILABLE.

(require racket/file
         rackunit
         "chat.rkt")

(define windows? (eq? (system-type 'os) 'windows))
(define racket-name (if windows? "racket.exe" "racket"))
(define mcp-name (if windows? "troupe-mcp.exe" "troupe-mcp"))

;; An installed bundle: only the companions, no Racket.
(define installed (make-temporary-directory "troupe-installed~a"))
(define companion (build-path installed mcp-name))
(call-with-output-file companion void)
(define spec (troupe-mcp-spec installed))
(check-equal? (hash-ref spec 'name) "troupe")
(check-equal? (hash-ref spec 'command) (path->string companion))
(check-equal? (hash-ref spec 'args) '())

;; A Linux package: the app in bin/, the companions one level up.
(define bin (build-path installed "bin"))
(make-directory bin)
(define spec-bin (troupe-mcp-spec bin))
(check-equal? (hash-ref spec-bin 'command) (path->string companion))

;; No companion at all: the spec still names the expected path next
;; to the app, and the engine reports the spawn for that session.
(define bare (make-temporary-directory "troupe-bare~a"))
(define spec-bare (troupe-mcp-spec (build-path bare "bin")))
(check-equal? (hash-ref spec-bare 'command)
              (path->string (build-path bare "bin" mcp-name)))
(delete-directory/files bare)

;; A source tree: Racket sits next to the running executable, so the
;; server is app/mcp.rkt run by it.
(define source (make-temporary-directory "troupe-source~a"))
(define racket (build-path source racket-name))
(call-with-output-file racket void)
(define spec2 (troupe-mcp-spec source))
(check-equal? (hash-ref spec2 'command) (path->string racket))
(define script (string-append (car (hash-ref spec2 'args))))
(check-true (file-exists? script))
(check-true (regexp-match? #rx"app[\\\\/]+mcp\\.rkt$" script))

(delete-directory/files installed)
(delete-directory/files source)

;; From a source tree started as `racket main.rkt` or `racket -e`, the
;; system reports only the word `racket` or nothing as the executable;
;; the default still resolves to a spec instead of failing at load.
(let ([spec-default (troupe-mcp-spec)])
  (check-equal? (hash-ref spec-default 'name) "troupe")
  (check-true (string? (hash-ref spec-default 'command))))
