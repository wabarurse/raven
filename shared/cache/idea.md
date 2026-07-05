both desktop and mobile versions will share the same cache
ie note1 and note2's contents are loaded on mobile and they will be cached via redis and also can be called from the desktop app
opened / cached data are stored as "tabs"

iPad App ]       <─── (WebSocket / API) ───>    [ Redis Server ]    <─── (WebSocket / API) ───>    [ Mac Desktop App ]
  Local RAM Cache                                   Central Cache                                      Local RAM Cache
  (note1, note2)                                    (note1, note2)                                     (note1, note2)