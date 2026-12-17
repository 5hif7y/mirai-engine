# Published multiplayer games

In an installed game made with the game template, open **Esc > Multiplayer** and choose
**Create match**. Use **Copy join code** to share the invitation. The host can close
admission, replace the code or remove a player.
Leaving starts a new solo world. Creating or joining also starts fresh.

- With the same version installed, open **Esc > Multiplayer** and choose **Paste code and join**.
- In the Mirai launcher, open **Friends** and choose **Paste join code**. Check the publisher,
  version and download size. Choose **Join match** if the exact version is installed, or
  **Install & join** to get it first. Joining by code needs no account or source project.
- To invite a friend, paste the host code there and choose **Invite to match**.
  The **Friends** badge counts incoming requests and live invitations. The friend opens
  **View match** to see the game and version before joining. Anyone with a live code
  may join a guest match. Never share it publicly unless that is intended.

Play coordinates the connection. Peers see one another's network addresses. Gameplay uses
direct UDP. If a router or firewall prevents a connection, try a different host or a
reachable dedicated server.

## Custom pause screens

The game template calls `multiplayer.match_menu` from its frame step. Pass a
`core.Ref(multiplayer.Match_Menu)`, a `^multiplayer.Match_Menu_Requests`, the request to open
the panel and `gui.menu_pressed(events)`. While it returns true, hide the pause screen. On
return, show pause again. The panel holds the solo clock and leaves network play running.
Creating and joining require an installed build configured for Play.
