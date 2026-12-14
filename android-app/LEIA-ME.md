# App Android (.apk) da Lilac&Co

O app é uma "casca" Android (Capacitor) que abre o site oficial:
https://lilaceco.github.io/lilac-app/

Por isso, **toda melhoria publicada no site já aparece no app**, sem reinstalar.

## Como gerar o .apk
Automático: a cada alteração nesta pasta (`android-app/`) ou no arquivo do workflow, o GitHub
gera um novo .apk (aba **Actions** → "App Android (APK)"). Também dá para rodar manualmente em
Actions → App Android (APK) → **Run workflow**.

O arquivo fica em **Releases → "App Android"** (link fixo):
https://github.com/lilaceco/lilac-app/releases/tag/app-android

## Observações
- `debug.keystore.b64` é a chave de assinatura de teste (senha "android", pública por natureza). Ela é fixa
  para que as atualizações instalem por cima da versão anterior. Para publicar na Google Play, criar uma
  chave de produção e guardá-la nos *Secrets* do GitHub (nunca no repositório).
- `icon.png` (ícone quadrado oficial) e `flor.png` (flor branca) viram os ícones e a abertura pelo `icones.py`.
- Permissões: Internet e Câmera (leitor de código de barras).
- No app, compartilhar a imagem do pedido usa os plugins Share e Filesystem do Capacitor.
