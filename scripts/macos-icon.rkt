#lang racket
;; Put the app icon into a built macOS bundle: the .icns goes into
;; Contents/Resources and Info.plist points at it. `raco glaze build --icon`
;; only sets the icon on the inner executable; the .app wrapper is what
;; Finder and the Dock read, so run this after every local build.
;;
;;   racket scripts/macos-icon.rkt [dist/Troupe.app] [dist/Troupe.icns]

(require racket/string)

(define args (vector->list (current-command-line-arguments)))
(define app (if (>= (length args) 1) (list-ref args 0) "dist/Troupe.app"))
(define icns (if (>= (length args) 2) (list-ref args 1) "dist/Troupe.icns"))

(define (die msg) (eprintf "~a\n" msg) (exit 1))

(unless (directory-exists? app) (die (format "no bundle at ~a; build first" app)))
(unless (file-exists? icns) (die (format "no icon at ~a; run scripts/make-icons.rkt icns" icns)))

(define resources (build-path app "Contents" "Resources"))
(make-directory* resources)
(copy-file icns (build-path resources "Troupe.icns") #t)

(define plist (build-path app "Contents" "Info.plist"))
(define pb "/usr/libexec/PlistBuddy")
(define name (path->string (file-name-from-path icns)))
;; "Add" creates the key, "Set" replaces one that is already there.
(define (plist-put key value)
  (unless (or (system* pb "-c" (format "Add :~a string ~a" key value) plist)
              (system* pb "-c" (format "Set :~a ~a" key value) plist))
    (die (format "PlistBuddy could not write ~a" key))))
(plist-put "CFBundleIconFile" name)
(plist-put "CFBundleIconName" "Troupe")

(printf "icon: ~a -> ~a\n" icns (build-path resources "Troupe.icns"))
