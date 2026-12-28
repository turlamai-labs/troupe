;; Update trust root for Troupe. Read by app/update.rkt and
;; scripts/make-update-manifest.sh.
;;   feed-url        HTTPS location of update-manifest.json (a release asset).
;;                   The edge (dl.jrtx.site) stands in front of the GitHub
;;                   release for reachability; the client falls back to
;;                   github.com when the edge is unreachable or does not verify.
;;   application-id  must equal `application_id` in every signed manifest.
;;   key-id          the key id the client accepts; scripts/update-keys.sh pins it.
;;   public-key      public key file relative to shared/ (Ed25519 SPKI, PEM).
;;   channel         stable or beta.
#hasheq((application-id . "io.glaze.Troupe")
         (feed-url . "https://dl.jrtx.site/turlamai-labs/troupe/releases/latest/download/update-manifest.json")
         (key-id . "troupe-2026-12")
         (public-key . "update-public.pem")
         (channel . "stable"))
