# WindowGrid

Un petit gestionnaire de fenêtres pour macOS, dans la barre des menus. Il place les fenêtres dans une moitié d’écran ou dans une grille personnalisable, et les fenêtres placées côte à côte peuvent se redimensionner ensemble.

- Application native, SwiftUI et AppKit, sans dépendance externe.
- Grille près du pointeur avec un raccourci global configurable.
- Redimensionnement de deux fenêtres voisines par leur jonction.
- Lancement à l’ouverture de session, au choix dans les préférences.

C’est un prototype : il n’y a pas encore de version signée et notarisée à télécharger, il faut le compiler. L’interface et la documentation sont en français.

## Compiler

Il faut macOS 14 ou plus récent pour l’application, et Xcode 27.2 ou plus récent pour la compiler (le projet utilise le format `project.xcproj`).

```bash
git clone https://github.com/terrygolaux/WindowGrid.git
```

Ouvrir `WindowGrid.xcodeproj`, puis lancer le schéma WindowGrid.

Par défaut, l’application est signée localement (« Sign to Run Locally »), sans compte Apple Developer. macOS peut alors redemander l’autorisation d’Accessibilité après chaque recompilation. Pour signer avec votre équipe, créez `Config/Local.xcconfig`, ignoré par Git :

```
DEVELOPMENT_TEAM = VOTRE_ID_D_EQUIPE
CODE_SIGN_IDENTITY = Apple Development
```

## Utilisation

1. Lancer WindowGrid : son icône apparaît dans la barre des menus.
2. Ouvrir « Préférences… » depuis l’icône dans la barre des menus et cliquer sur « Autoriser l’accès… » si nécessaire.
3. Dans Réglages Système > Confidentialité et sécurité > Accessibilité, activer WindowGrid. Ajouter le binaire avec le bouton + si nécessaire.
4. Pour placer une fenêtre dans une moitié, l’activer puis choisir « Moitié gauche » ou « Moitié droite » dans les préférences.
5. Pour afficher la grille près du pointeur, appuyer sur **⌃⌥G** (Contrôle + Option + G par défaut) ou choisir « Afficher la grille » dans le menu. Cliquer sur une cellule ou faire glisser sur plusieurs cellules, puis relâcher pour appliquer le placement. Échap, un clic dans une autre application ou le même raccourci annulent. La fenêtre cible est figée pendant la sélection.
6. Dans les préférences, régler le raccourci et les dimensions de la grille pour les prochaines ouvertures. La grille représente la surface utile de l’écran cible.

La permission est vérifiée à nouveau pendant le suivi et avant chaque action.
Le dialogue système ne peut pas accorder la permission à la place de l’utilisateur.
Si macOS conserve une autorisation obsolète après une reconstruction ou un déplacement du binaire,
supprimer puis ajouter de nouveau WindowGrid dans la liste. Une identité de signature et un emplacement
stables sont préférables pour l’usage quotidien.

## Architecture et décisions macOS

- WindowGrid utilise une scène MenuBarExtra et une fenêtre de préférences SwiftUI. `LSUIElement=YES` masque l’app dans le Dock et le sélecteur d’applications.
- ContentView et GridPlacementView : interface SwiftUI ; MenuModel : état observable et orchestration, sans Combine.
- GridOverlayController enregistre le raccourci global configurable avec `RegisterEventHotKey` dès le lancement et ouvre un panneau AppKit non activant. Les préférences affichent l’état du raccourci et le journal utilise la catégorie `GlobalShortcut`.
- WindowEngine : accès AppKit et ApplicationServices exclusivement publics, isolés sur MainActor.
  NSWorkspace fournit l’application au premier plan ; AXFocusedWindow fournit sa fenêtre.
  Une tâche interroge le focus toutes les 500 ms, y compris les changements dans la même application.
  Elle conserve la référence AX lorsque notre propre interface prend le focus.
  Une application externe sans fenêtre valide efface la cible précédente pour éviter un placement involontaire.
  Ce suivi échantillonné peut manquer un changement très bref ; un futur moteur pourra utiliser AXObserver.
- WindowGeometry : fonctions pures en points logiques, indépendantes d’AppKit et de SwiftUI.
  L’écran est celui ayant la plus grande intersection avec la fenêtre ; les égalités privilégient le premier.
  Une fenêtre hors de tous les écrans produit une erreur.
  Les écrans sont relus à chaque placement.

AppKit utilise un axe Y montant. Accessibility utilise un axe Y descendant depuis le haut de l’écran
principal : yAX = hauteurDuHautPrincipal - maxYAppKit. La conversion utilise le premier NSScreen,
et non NSScreen.main, qui peut changer avec le focus. Cela gère aussi les écrans à gauche ou au-dessus.
visibleFrame exclut les zones réservées au Dock et à la barre des menus, selon leur configuration courante.
Les moitiés d’une largeur impaire se partagent tous les points sans trou ni chevauchement.

Pour un placement dans la grille ou dans une moitié, le moteur vérifie que la position et la taille
sont modifiables, écrit taille/position/taille, puis relit le résultat après 150 ms.
Les erreurs AX contiennent l’opération et le code numérique. Un écart supérieur à deux points
est signalé. Une erreur peut laisser un placement partiel.
Les fenêtres fermées, réduites ou les applications quittées ne sont pas remplacées silencieusement.
Le plein écran, les fenêtres protégées et les tailles minimales propres aux applications peuvent empêcher le placement.
WindowGrid ne change pas les Spaces, ne sort pas du plein écran et ne nécessite ni capture d’écran ni Apple Events.
Les appels AX sont synchrones : leur délai est limité à 300 ms, mais une application récalcitrante
peut encore brièvement bloquer le thread principal. À revoir pour un moteur de production.

## Sandbox et permissions

ENABLE_APP_SANDBOX est désactivé pour WindowGrid, en Debug et Release, pour permettre le contrôle des fenêtres externes.
Le contrôle Accessibility des autres applications n’est pas compatible avec App Sandbox :
la permission TCC d’Accessibilité ne contourne pas cette restriction.
ENABLE_USER_SCRIPT_SANDBOXING concerne les scripts de compilation et reste indépendant.
Il n’y a aucun entitlement privé ou temporaire ajouté, aucune automatisation AppleScript,
et aucune clé NSAccessibilityUsageDescription nécessaire pour ces appels AX.
La demande utilise AXIsProcessTrustedWithOptions ; le contrôle courant utilise AXIsProcessTrusted.
Une distribution future devra tenir compte de cette architecture hors sandbox, typiquement avec
signature Developer ID et notarisation hors du Mac App Store.

## Compilation et tests

Le schéma partagé WindowGrid inclut WindowGridTests. Les tests utilisent Swift Testing.
WindowGridTests/WindowGeometry.swift est un lien symbolique vers le fichier de production :
les tests compilent les vrais calculs, sans lancer l’app ou demander Accessibility.

```sh
xcodebuild -project 'WindowGrid.xcodeproj' -scheme WindowGrid -configuration Debug -destination 'platform=macOS' build
xcodebuild -project 'WindowGrid.xcodeproj' -scheme WindowGrid -configuration Debug -destination 'platform=macOS' test
```

Les tests couvrent le placement en grille, les repères multi-écrans, l’association des fenêtres
et la géométrie des jonctions. Ils vérifient notamment l’arrondi de la jonction commune,
les largeurs minimales et la conservation des bords extérieurs.
Pour la recette macOS, vérifier le glissement dans les deux sens avec deux applications
différentes, la taille minimale, le replacement d’une fenêtre et le masquage de la poignée
lorsqu’une autre fenêtre recouvre la jonction.

Documentation Apple :
- [MenuBarExtra et LSUIElement](https://developer.apple.com/documentation/swiftui/menubarextra)
- [NSScreen.visibleFrame](https://developer.apple.com/documentation/appkit/nsscreen/visibleframe)
- [API AXUIElement](https://developer.apple.com/documentation/applicationservices/axuielement_h)

## Redimensionnement par jonction

1. Placer deux fenêtres avec WindowGrid dans des zones horizontales adjacentes du même écran, avec le haut et le bas alignés.
2. Survoler leur jonction pour afficher la poignée à double flèche. Une fenêtre qui recouvre la jonction masque la poignée.
3. Faire glisser la poignée pour prévisualiser les deux tailles, puis relâcher pour les appliquer. Les bords extérieurs de la paire restent en place.
4. Dans les préférences, « Dissocier » oublie le groupe sélectionné et « Dissocier tous les groupes » les oublie tous. L’option « Associer automatiquement les fenêtres voisines » permet de désactiver la fonction.

WindowGrid associe automatiquement les fenêtres placées pendant la session. Si l’une d’elles
est replacée à côté de la même voisine, le groupe peut se reformer. Plusieurs groupes peuvent
coexister. La poignée commune est disponible pour les paires. Pour une chaîne de trois fenêtres
ou plus, tirer le bord natif d’une fenêtre ajuste sa voisine directe.

La poignée utilise la même jonction arrondie pour l’aperçu et les deux fenêtres. Au relâchement,
WindowGrid réduit d’abord la fenêtre concernée et relit le cadre avant d’agrandir la voisine.
Si l’application impose une largeur minimale, la jonction peut s’arrêter à cette limite sans
perdre le groupe. L’aperçu réutilise la largeur mesurée lors des gestes rapprochés.
Si les deux cadres ne peuvent pas être appliqués, WindowGrid tente de rétablir les cadres précédents.
Un changement d’écran, la fermeture ou la réduction d’une fenêtre peuvent mettre fin au suivi.

Le journal local `JunctionResize` permet de retrouver l’issue d’un glissement, les dimensions
demandées et relues, ainsi que les délais d’écriture et de relecture.

```sh
log show --last 10m --style compact --predicate 'subsystem == "dev.terry.WindowGrid" AND category == "JunctionResize"'
```

Référence Apple : [AXObserver et sa source de run loop](https://developer.apple.com/documentation/applicationservices/1459139-axobservergetrunloopsource).

## Licence

[MIT](LICENSE).
