# packettracer-box

Cisco Packet Tracer containerizado via Podman + Distrobox, para rodar em Fedora
(ou qualquer distro não-Debian) sem sujar o host.

## Objetivo

Rodar o Packet Tracer numa distro que não é Ubuntu, com duas regras:

1. **O host não é tocado.** Nenhuma lib, nenhum `/opt`, nenhum pacote convertido.
   Só um `.desktop` em `~/.local/share/applications`.
2. **Nada é configurado à mão depois do build.** Tudo que o container precisa está
   versionado neste repositório e entra na imagem via `COPY`. Configuração que se
   digita é configuração que se perde ao trocar de máquina.

O resultado é um repositório que é uma receita: em máquina nova, clonar, deixar o
`.deb` na pasta e rodar um comando.

## Link de download

https://www.netacad.com/resources/lab-downloads?courseLang=en-US

O `.deb` **não** vai para o Git. Está no `.gitignore` por dois motivos: são ~400 MB
que ficariam no histórico para sempre, e redistribuir o binário viola a licença do
NetAcad. O repositório guarda a receita; o binário cada máquina baixa por conta
própria. Pelo mesmo motivo, se um dia a imagem for para um registry, o package
precisa ser **privado**.

## Instalação e uso

```bash
git clone <repo> && cd packettracer-box
# baixar o .deb do Packet Tracer em netacad.com e deixar nesta pasta
./run.sh
```

É isso. O `run.sh` builda a imagem se não existir, cria a distrobox se não existir,
escreve o `.desktop` no host e abre o programa.

Ele é **idempotente**: rodar dez vezes seguidas dá o mesmo resultado. Por isso
serve tanto de instalador quanto de comando de lançamento — não há dois comandos
para lembrar.

| Comando | Quando |
|---|---|
| `./run.sh` | Sempre. Instala na primeira vez, lança nas seguintes. |
| `./run.sh arquivo.pkt` | Abre um arquivo direto. |
| `./run.sh --rebuild` | Depois de mudar o `Dockerfile` ou o wrapper `pt`. Derruba imagem e box e refaz. |

Depois da primeira execução o programa também aparece no menu do desktop como
"Cisco Packet Tracer".

Custos medidos nesta máquina (Fedora 44, RTX 3050):

| | |
|---|---|
| Primeiro `./run.sh` (build completo) | ~3 min |
| Lançamentos seguintes | ~3 s |
| Imagem final | 1.21 GB |

## Motivação

O Packet Tracer só é distribuído como `.deb` para Ubuntu. Isso deixa três caminhos
ruins e um bom:

| Caminho | Problema |
|---|---|
| Trocar a distro do host por Ubuntu | Kernel e drivers mais velhos. Em hardware novo (ex.: NVIDIA Blackwell) isso custa caro. |
| `alien` para converter `.deb` → `.rpm` | Funciona por acidente, quebra na primeira atualização. |
| Extrair o `.deb` na unha em `/opt` | Fora do caminho suportado, e cada nova versão exige repetir o processo manualmente. |
| **Container com o Ubuntu dentro** | O host permanece Fedora. O kernel é sempre o do host, então a idade da base do container é irrelevante. |

## Como a imagem é montada

O `Dockerfile` tem dois estágios.

**Estágio 1 (descartável):** desempacota o `.deb` e extrai o AppImage que ele
contém. Nada daqui vai para a imagem final além da árvore extraída — os 403 MB do
`.deb` ficam nesta camada, que é jogada fora.

**Estágio 2 (final):** instala as libs de sistema, copia a árvore extraída para
`/opt/pt` e copia os dois scripts do repositório (`pt` e `pt-host-open`).

O que isso compra:

- **Start em ~3 s em vez de ~7 s.** A árvore já está pronta na imagem; não há nada
  para descompactar a cada execução.
- **Zero RAM desperdiçada.** A alternativa (ver problema 3) descompactava 828 MB em
  `/tmp` a cada start — e `/tmp` no Fedora é tmpfs, ou seja, RAM.
- **Nenhum ruído de erro.** Os scripts de pós-instalação da Cisco nunca rodam (ver
  problema 6).
- **Imagem menor:** 1.21 GB contra 1.3 GB da versão anterior, que carregava o
  `.deb` duas vezes.

| | |
|---|---|
| `.deb` baixado | 403 MB |
| AppImage dentro dele | 403 MB (o `.deb` é um envelope para um único arquivo) |
| Árvore extraída | 828 MB |
| Imagem final | 1.21 GB |

## Problemas encontrados e por quê

Registrado porque cada um destes tem uma causa não-óbvia que vale reconhecer da
próxima vez.

### 1. `--mount=type=bind` não funciona no Podman como no Docker

A primeira versão do Dockerfile usava bind mount para expor o `.deb` durante o
build sem criar camada:

```dockerfile
RUN --mount=type=bind,source=${PT_DEB},target=/tmp/pt.deb apt-get install -y /tmp/pt.deb
```

Falhou com `E: Unsupported file /tmp/pt.deb`. Duas causas empilhadas:

- O **buildah** (motor por trás do `podman build`) não expande `ARG` dentro das
  opções do `--mount`. O `source=` ficou vazio.
- Sem `source=`, o buildah **não assume o contexto de build como padrão** — isso é
  comportamento do buildkit do Docker, não do buildah. Ele monta um diretório
  vazio e não avisa.

Diagnóstico que separou isso de um problema de SELinux:

```bash
podman run --rm -v "$PWD:/ctx:ro,Z" ubuntu:24.04 ls -la /ctx
```

Os arquivos apareceram, logo o bind mount e a rotulagem SELinux estavam saudáveis —
o problema era só do buildah no contexto de build.

**Solução:** `COPY`, que é universal e expande glob nativamente. A camada
permanente que isso custava deixou de ser problema quando o `COPY` foi para o
estágio descartável.

### 2. O Packet Tracer 9 é um AppImage

O `Depends` do `.deb` denuncia:

```
Depends: coreutils, libc-bin, libfuse2, libzstd1, libpcre2-dev, sudo,
         xdg-utils, gtk-update-icon-cache, libc6, libstdc++6, bash
```

Nenhuma lib do Qt. `libfuse2` + `libzstd1` = AppImage. Confirmado inspecionando o
pacote:

```bash
ar p CiscoPacketTracer_901_Ubuntu_64bit.deb data.tar.xz | tar -tJ
# ./opt/pt/packettracer.AppImage
```

O `.deb` inteiro é um envelope para depositar um único arquivo.

Detalhe: `libpcre2-dev` como dependência de runtime é erro de empacotamento da
Cisco — `-dev` é pacote de headers. Inofensivo, mas revelador da qualidade da lista.

### 3. FUSE não funciona no container

```
fuse: failed to exec fusermount: No such file or directory
Cannot mount AppImage, please check your FUSE setup.
```

Não é o `/dev/fuse` que falta — é o binário `fusermount`. O `libfuse2` fornece a
biblioteca; o helper *setuid* que efetivamente monta vem em outro pacote, que a
Cisco não declarou.

Dava para instalar o pacote certo, mas FUSE em container rootless depende de setuid
e de `/dev/fuse` — exatamente o tipo de dependência que quebra de novo em outra
máquina. A saída foi **eliminar o FUSE da equação**.

A primeira tentativa foi `APPIMAGE_EXTRACT_AND_RUN=1`, que faz o AppImage se
descompactar em `/tmp` e executar de lá. Funcionava, mas custava 2–4 s de start e
828 MB de `/tmp` a cada execução — e como o distrobox monta o `/tmp` do host, que
no Fedora é tmpfs, esses 828 MB eram **RAM**, não disco.

A solução atual extrai no build, de uma vez. O detalhe que a torna possível: o
`--appimage-extract` é feito pelo runtime do próprio AppImage, que é um **binário
estático**, e não pelo FUSE:

```bash
$ ldd packettracer.AppImage
	not a dynamic executable
```

Por isso o estágio de extração roda num `ubuntu:24.04` pelado, sem `libfuse2`, sem
`fusermount` e sem `/dev/fuse`.

### 4. Como a lista de libs foi derivada

AppImage tem uma *excludelist* deliberada: `libGL`, glibc, `libX11`, drivers de
vídeo e afins ficam de fora, porque precisam casar com o hardware e o driver do
host. Se o AppImage embutisse o próprio `libGL`, não conseguiria falar com a GPU.

Por isso a lista de libs no Dockerfile é necessária mesmo com o Qt6 embutido. O
problema é *descobrir* a lista. Descobrir por erro é caro e, no caso dos plugins,
quase impossível:

- O loader reporta só o **primeiro** `DT_NEEDED` que falha. Cada lib faltante custa
  um ciclo build → launch → ler o erro.
- Pior: as libs dos plugins do Qt são carregadas via `dlopen`, e falha de `dlopen`
  produz erro genérico e inútil (`could not load the Qt platform plugin "xcb"`),
  sem dizer qual arquivo faltou.

A lista foi derivada de uma vez, rodando `ldd` em todos os ELF da árvore extraída,
**dentro do container** (o host é Fedora, com soname e caminhos diferentes — `ldd`
no host daria a resposta errada):

```bash
podman run --rm localhost/packettracer:901 bash -c '
  export LD_LIBRARY_PATH=/opt/pt/opt/pt/bin:/opt/pt/usr/lib
  find /opt/pt -type f \( -name "*.so" -o -name "*.so.*" -o -perm -u+x \) -print0 \
    | xargs -0 -r -n1 ldd 2>/dev/null \
    | grep "not found" | awk "{print \$1}" | sort -u'
```

O `LD_LIBRARY_PATH` é obrigatório: sem ele o `ldd` acusa as próprias libs do Qt6
que o AppImage traz, e a saída vira quase toda falso-positivo.

Para saber *quem* precisa de cada lib — útil para decidir se uma pode ficar de
fora — trocar o `xargs` por um laço que imprime o arquivo junto:

```bash
find /opt/pt -type f \( -name "*.so" -o -name "*.so.*" -o -perm -u+x \) -print0 \
  | while IFS= read -r -d "" f; do
      m=$(ldd "$f" 2>/dev/null | grep "not found" | awk '{print $1}' | tr '\n' ' ')
      [ -n "$m" ] && echo "$f <= $m"
    done
```

Duas coisas que esse método revelou e que tentativa-e-erro teria escondido:

- `libharfbuzz.so.0`, `libSM.so.6` e `libICE.so.6` são exigidas pelo
  `platforms/libqxcb.so` — o plugin de plataforma. Faltando qualquer uma, o erro
  seria o genérico do `dlopen`, sem pista.
- Ao trocar para o multi-stage, o `apt-get install` do `.deb` deixou de existir — e
  com ele **oito libs que suas dependências transitivas cobriam por acidente**
  (`libEGL`, `libfontconfig`, `libXcomposite`, `libXfixes`, `libXrandr`,
  `libxkbfile`, `libICE`, `libSM`). A lista de `Depends` da Cisco está errada, mas
  o fechamento transitivo dela estava acidentalmente certo. A varredura pegou as
  oito antes do primeiro launch.

**Três libs ficam de fora de propósito:** `libinput10`, `libmtdev1` e `libts0`. São
exigidas só pelo `platforms/libqlinuxfb.so`, o backend de framebuffer/touchscreen
do Qt, que nunca é carregado num desktop com X ou Wayland. A varredura continua
acusando as três — é esperado, não é regressão.

### 5. Wayland

O Qt embutido no PT não lida bem com o backend Wayland. O wrapper força XWayland:

```bash
export QT_QPA_PLATFORM=xcb
```

O PT 9 usa Qt6, que tem suporte Wayland decente, então vale testar sem a variável —
rodaria nativo, com HiDPI e escalonamento corretos. As libs necessárias
(`libwayland-cursor0`, `libwayland-server0`) já estão na imagem justamente para
esse teste ser barato: comentar a linha no `pt` e `./run.sh --rebuild`.

### 6. Ruído cosmético na saída (resolvido)

A versão anterior cuspia isto a cada start:

```
pt-manage.sh: line 26: gsettings: command not found
pt-manage.sh: line 134: update-desktop-database: command not found
ln: failed to create symbolic link '...index.theme': File exists
xdg-icon-resource: file '48' does not exist
```

Causa: o `AppRun` da Cisco chama o `pt-manage.sh`, que tenta registrar ícones e MIME
types num ambiente desktop completo, que não existe dentro do container.

Desapareceu porque o wrapper `pt` **não chama o `AppRun`** — ele replica só o
`launch_pt()` (o `cd` para `bin/`, o `LD_LIBRARY_PATH`, o `exec ./PacketTracer`) e
pula o resto. A integração real com o desktop é feita pelo `.desktop` que o `run.sh`
escreve no host, onde ela funciona.

Vale registrar por que pular é seguro. O `postinst` do `.deb` parece fazer muita
coisa, mas quase tudo está dentro de um `if false ; then`. O que de fato executa é:

```bash
sudo ln -sf /opt/pt/packettracer.AppImage /usr/local/bin/packettracer
/usr/local/bin/packettracer --pt-activate
```

Um symlink e a ativação. E a ativação, no `pt-manage.sh`, é: aceitar o EULA
(gravando um marcador) e registrar ícone/MIME. O registro é o que não funciona aqui
e o `run.sh` já faz. Quanto ao EULA, o próprio script da Cisco aceita
automaticamente quando não há terminal interativo, e o marcador vive em
`~/.local/.packettracer/` **dentro do `--home` da box**, ou seja, persiste entre
rebuilds.

### 7. O login do NetAcad precisa de um navegador que não existe no container

Este é o problema que a versão anterior escondia: o PT abria, mas não servia.

O PT 9 não pede usuário e senha numa janela própria. Ele faz OAuth — pede ao
sistema para abrir a URL de autenticação no navegador e espera o callback. Dentro
do container não há navegador, então o `xdg-open` do Ubuntu percorre a lista inteira
e desiste:

```
/usr/bin/xdg-open: 882: firefox: not found
/usr/bin/xdg-open: 882: chromium: not found
...
xdg-open: no method available for opening 'https://auth.netacad.com/auth/realms/skillsforall/protocol/openid-connect/auth?...'
```

Instalar um navegador no container resolveria pelo lado errado: centenas de MB para
duplicar algo que o host já tem, e o login cairia num perfil separado do navegador
que a pessoa realmente usa.

O distrobox monta `distrobox-host-exec` dentro da box exatamente para este caso.
O repositório traz o `pt-host-open`, que delega:

```bash
exec distrobox-host-exec xdg-open "$@"
```

Ele é instalado com dois nomes de propósito, para cobrir as duas formas de o PT
pedir a abertura da URL:

- como `/usr/local/bin/pt-host-open`, apontado pelo `$BROWSER` que o wrapper
  exporta — o `xdg-open` do Ubuntu honra `$BROWSER`, então isso cobre o caso de o
  PT chamar `/usr/bin/xdg-open` por caminho absoluto;
- como `/usr/local/bin/xdg-open` (symlink), que ganha do `/usr/bin/xdg-open` porque
  `/usr/local/bin` vem antes no `PATH` — cobre o caso de chamada por nome.

Assim a URL de login abre no navegador padrão do host, na sessão que já está
logada, em vez de morrer dentro do container.

O que foi verificado direto: o `distrobox-host-exec` executa no host e encontra lá
o `xdg-open` e o navegador padrão. O caminho completo — PT pedindo a URL, shim
delegando, Firefox abrindo — só é exercitado num login de verdade, com o marcador
em `~/.local/share/packettracer` apagado. Se algum dia o login voltar a falhar, é
aqui que se olha primeiro.

### 8. QtWebEngine e o barramento de sistema do dbus

```
ERROR:bus.cc(407)] Failed to connect to socket /run/dbus/system_bus_socket
```

O QtWebEngine (que renderiza a tela de login) procura o barramento de **sistema**
do dbus. O distrobox expõe o do host em `/run/host`, mas não no caminho padrão — e
não dá para resolver com symlink na imagem, porque `/run` é tmpfs e é recriado a
cada start do container.

O wrapper resolve com uma variável, sem privilégio nenhum:

```bash
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/host/run/dbus/system_bus_socket
```

Condicionado a o socket existir, para o wrapper continuar funcionando se a imagem
for usada fora de uma distrobox.

## Estrutura

```
packettracer-box/
├── Dockerfile     # dois estágios: extrai o AppImage, depois monta a imagem final
├── pt             # lançador, vai para /usr/local/bin/pt
├── pt-host-open   # abre URLs no host (login OAuth), vai para /usr/local/bin/
├── run.sh         # build + create + launch, idempotente
├── .gitignore     # ignora *.deb
└── README.md
```

O `pt` e o `pt-host-open` são arquivos comuns no repositório, não heredocs gerados
em runtime. Isso evita escapar `$@`, evita quebra ao copiar e colar, e garante que
os dois existam em qualquer clone.

## Manutenção

**Nova versão do Packet Tracer:** baixar o `.deb` novo na pasta e rodar `./run.sh`.
A tag da imagem é derivada do nome do arquivo, então versões diferentes convivem sem
se sobrescrever.

**Mudou o `Dockerfile` ou o wrapper:** `./run.sh --rebuild`. O resto do script é
idempotente por design (não recria o que já existe), então sem o `--rebuild` a
mudança não tem efeito.

**Verificar se a aceleração de vídeo pegou:**

```bash
distrobox enter pt -- bash -c 'apt-get install -y mesa-utils && glxinfo -B | grep -i renderer'
```

`llvmpipe` significa rasterização por software — a animação de pacotes vai engasgar
em topologia grande.

**Verificar se nenhuma lib está faltando:** o comando do problema 4. A saída
esperada são exatamente as três libs do `linuxfb`; qualquer outra é regressão.

**Idioma:** definido dentro do programa, em `Options → Preferences → Interface →
Languages`.

**O que persiste entre rebuilds:** preferências, `.pkt` salvos, marcador de EULA e
login do NetAcad. Tudo vive em `~/.local/share/packettracer`, que é o `--home` da
distrobox, fora da imagem. Apagar esse diretório força o primeiro-uso completo — é
o jeito de testar o fluxo de login do zero.

**Teste do zero (simular máquina nova):**

```bash
distrobox rm -f pt
podman rmi -f localhost/packettracer:901
podman image prune -af     # camadas dangling, o estágio de extração, o ubuntu base
podman volume prune -f     # volumes órfãos que o distrobox deixa a cada create
./run.sh
```

O `-a` do `image prune` remove toda imagem não usada, não só as deste projeto.

## Otimizações pendentes

**Enxugar a lista de libs.** A árvore extraída traz 19 libs em `usr/lib`, entre elas
`libxcb-cursor`, `libxcb-icccm`, `libxcb-keysyms`, `libxcb-randr`,
`libxcb-render-util` e `libxcb-shape` — que o Dockerfile também instala via `apt`.
Como `usr/lib` está no `LD_LIBRARY_PATH`, as versões embutidas é que são usadas, o
que sugere que seis pacotes podem sair. **Não testado.** O jeito de verificar é
tirar os seis, rebuildar e rodar a varredura do problema 4: se ela continuar
acusando só as três libs do `linuxfb`, a remoção é segura.

**Testar Wayland nativo.** Ver problema 5.
