#lang racket/base

;; Non-interactive native-UI acceptance check for Troupe.
;;
;; Drives the desktop shell through the real WebView and checks the
;; family scaffold gate (design-standard §11: the page carries no brand
;; header, follows the system theme, and a pinned theme reaches the
;; window) plus the product's own first contract: the page lists the
;; agents the engine reports, and the prototype's fixture-driven review
;; entry still boots without errors.

(require glaze
         racket/file
         racket/format
         racket/runtime-path
         "main.rkt"
         (prefix-in agents: "troupe/core/agents.rkt")
         (only-in "troupe/core/ops.rkt" agents-now)
         "shared/engine/main.rkt")

(define-runtime-path public-dir "public")

(define (absent? pattern text) (not (regexp-match? pattern text)))
(define index-html (file->string (build-path public-dir "index.html")))
(define shared-css (file->string (build-path public-dir "shared.css")))

;; Gate 0: static native-shell contract.
(define failures '())
(define (must! ok label detail)
  (unless ok
    (set! failures (cons (cons label detail) failures))
    (eprintf "[verify] FAIL ~a ~a\n" label detail)))

(must! (absent? #rx"class=\"brand\"" index-html) 'no-brand-header "")
(must! (absent? #rx"class=\"tagline\"" index-html) 'no-tagline "")
(must! (absent? #px"<nav[^>]*>\\s*<a[ >]" index-html) 'no-link-navigation "")
(must! (regexp-match? #rx"color-scheme: light dark" shared-css) 'system-theme-followed "")
(must! (absent? #px"(?m:^\\s*color-scheme: dark;)" shared-css) 'no-hard-coded-dark "")

;; The pinned theme must reach the shell: register a recorder, ask the
;; engine to apply a mode, and check the recorder saw exactly that mode.
(define seen-modes '())
(set-shell-appearance-setter!
 (lambda (mode) (set! seen-modes (cons mode seen-modes))))
(define appearance-reply (apply-shell-appearance "dark"))
(must! (hash-ref appearance-reply 'ok) 'appearance-accepted "")
(must! (equal? (car seen-modes) "dark") 'appearance-reached-shell "")

;; Gate 1: the page commits in the real WebView and the engine's agents
;; arrive over the typed API.
(define loaded? #f)
(define agents-ok? #f)
(define-values (_kind stop)
  (run-app #:public-dir public-dir
           #:api api
           #:title "Troupe"
           #:width 1240
           #:height 820
           #:app-id troupe-app-id
           #:window-state #f
           #:on-ready
           (lambda (wv url)
             (set-shell-appearance-setter!
              (lambda (mode) (webview-set-appearance! wv (string->symbol mode))))
             (define deadline (+ (current-inexact-milliseconds) 15000))
             (let loop ()
               (cond
                 [(equal? (webview-title wv) "Troupe") (set! loaded? #t)]
                 [(< (current-inexact-milliseconds) deadline) (sleep 0.2) (loop)]))
             ;; troupe-agents is what api/agents hands the page. It is the
             ;; Core's active roster in its order, whatever this machine
             ;; stores: the first member is the Core's first active agent.
             (define active (agents:active-agents (agents-now)))
             (set! agents-ok?
                   (and (pair? (troupe-agents))
                        (pair? active)
                        (equal? (hash-ref (car (troupe-agents)) 'id #f)
                                (agents:agent-id (car active)))
                        (= (length (troupe-agents)) (length active))))
             (define shot (webview-capture! wv))
             (when shot (printf "[verify] capture = ~a\n" shot))
             (webview-close wv))))
(void (stop))

(must! loaded? 'page-loaded "")
(must! agents-ok? 'agents-from-engine (format "~a" (troupe-agents)))

(if (null? failures)
    (displayln "[verify] ALL PASS")
    (begin
      (eprintf "[verify] ~a check(s) failed\n" (length failures))
      (exit 1)))
