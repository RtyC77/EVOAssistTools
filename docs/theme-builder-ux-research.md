# Theme Builder: pesquisa de UX e os modos Básico e Avançado

Objetivo: deixar o Theme Builder fácil e rápido para quem tem pouca prática com computador,
sem perder as ferramentas que já existem.

## O que a pesquisa diz

| Fonte | O que aproveitamos |
|---|---|
| [NN/g: Wizards](https://www.nngroup.com/articles/wizards/) | Assistentes passo a passo servem para iniciantes e para tarefas pouco frequentes, como configurar algo. Montar o tema de um quiosque é as duas coisas. |
| [NN/g: Progressive Disclosure](https://www.nngroup.com/articles/progressive-disclosure/) e [vídeo](https://www.nngroup.com/videos/progressive-disclosure/) | Mostrar primeiro só o essencial e deixar o resto num segundo nível fácil de achar. Mais de dois níveis confunde. Daí: só dois modos, Básico e Avançado, com o seletor sempre visível. |
| [Microsoft: Wizards (Windows UX guide)](https://learn.microsoft.com/en-us/windows/win32/uxguide/win-wizards) | Passos curtos, botões Voltar/Avançar sempre no mesmo lugar, a última página diz o que vai acontecer. |
| [Visa Design: Wizard](https://design.visa.com/patterns/wizard/usage/) | Agrupar as escolhas do jeito que a pessoa pensa, não do jeito que o sistema guarda os dados. |
| [UXmatters: Wizards vs. Forms](https://www.uxmatters.com/mt/archives/2011/09/wizards-versus-forms.php) | Iniciantes preferem assistentes; quem usa todo dia prefere tudo numa tela. Por isso os dois modos convivem. |
| [UNESCO: diretrizes de inclusão digital](https://webarchive.unesco.org/web/20200601002217/https://en.unesco.org/sites/default/files/unesco-pearson_draft_guidelines_for_digital_inclusion.pdf) | Partir das habilidades que a pessoa já tem; conteúdo claro e relevante. |
| [digital.gov.au: pouca familiaridade digital](https://digital.gov.au/sites/default/files/documents/2024-10/Low%20digital%20literacy%20poster_0.pdf) | Instruções passo a passo e uma chamada de ação clara por tela. |
| [UserTesting: baixa alfabetização](https://www.usertesting.com/blog/low-literacy) | Linguagem simples e poucos campos: quem lê com dificuldade lê palavra por palavra e se assusta com formulários. |
| [ICTworks: usuários de baixa alfabetização](https://www.ictworks.org/traits-low-literacy-technology-users/) | Muita gente tem medo de "quebrar" algo. A interface precisa tranquilizar e perdoar erros. |
| [Teardown do onboarding do Canva](https://supademo.com/user-flow-examples/canva) e [case UserTesting × Canva](https://www.usertesting.com/blog/canva-case-study) | Nunca começar com a tela em branco: começar por um modelo pronto. Usuários diziam "não sou criativo o bastante"; vitórias pequenas e rápidas ajudam. |

## Como isso virou interface

**Modo Básico** (padrão na primeira visita): três passos, uma decisão por passo.

1. **Choose a look**: cartões grandes com a tela inicial de verdade de cada tema, não uma amostra de cores. A pessoa reconhece em vez de imaginar.
2. **Adjust (optional)**: só três coisas: idiomas, cor da barra de cima e cor do botão principal. Paletas prontas em vez de seletor de cor livre, com a opção "Original" para voltar. Prévia ao vivo ao lado. Se a cor escolhida deixar texto difícil de ler, aparece um aviso em linguagem simples.
3. **Check and download**: as 13 telas como vão ficar (desenhadas a partir do projeto, então é exatamente o que vai no ZIP), abas por idioma e o botão verde **Download theme** no mesmo lugar onde estava o **Next**.

Outros detalhes:
- Barra de progresso "1, 2, 3" e "Step X of 3" sempre visíveis.
- Botões de 48px ou mais de altura, texto de 16px, foco de teclado visível.
- Nada muda no projeto até a entrada no último passo (Check and download). Se já existe um design nas telas, uma pergunta em linguagem simples confirma antes de substituir. Ver "Navigation without Next" abaixo.
- Os atalhos do editor (Ctrl+Z, letras de ferramenta) ficam desligados no Básico, para uma tecla apertada sem querer não mexer numa tela que a pessoa não está vendo.
- "Go to screen" na checagem de export e o link "Change a detail in Advanced mode" levam ao Avançado.

**Modo Avançado**: o editor completo de antes, sem mudanças. Os dois modos usam as mesmas funções
(`applyTheme`, a checagem de export), então um tema começado num modo abre igual no outro.
O modo escolhido fica salvo no navegador (`tb_mode`).

## Próximos passos sugeridos

- Testar com 3 a 5 pessoas do público real (operadores de loja). A literatura avisa que diretrizes nem sempre funcionam na prática sem teste com o público.
- A checagem de export mostra avisos técnicos ("text shrunk to 77%") mesmo nos temas prontos. Para o Básico, vale resumir isso ou corrigir o tamanho dos textos nos temas.
- Envio do logo da loja no passo 2, se os temas ganharem um lugar para ele.

## Slideshow da tela de cima (passo 4 do Básico)

**O que a pesquisa mostrou**

- Os sistemas de sinalização digital tratam a ordem e o tempo como duas ações separadas: arrastar para ordenar e definir a duração de cada item ([AIScreen](https://www.aiscreen.io/?p=26362), [NowSignage](https://knowledgebase.nowsignage.com/how-to-change-the-order-of-a-screens-content), [Mvix](https://mvix.com/?p=10871)).
- O [NowSignage](https://knowledgebase.nowsignage.com/how-to-change-the-order-of-a-screens-content) usa uma alça de seis pontos em cada linha para arrastar.
- O [Play Signage](https://playsignage.com/support/playlists) permite mudar a duração de vários slides de uma vez.
- Nenhuma dessas fontes trata de teclado. O WCAG 2.2 pede uma alternativa para arrastar (critério 2.5.7, Dragging Movements).
- Para os textos: sites de fliperamas e centros de entretenimento falam do cartão como algo para carregar e usar em qualquer jogo ([Castle Fun Park](https://www.castlefunpark.com/what-to-do/arcade/)). Os guias de sinalização recomendam explicar como carregar o cartão e anunciar promoções nas telas ([Party Center Software](https://www.partycentersoftware.com/blog/3-guest-experience-tips-to-grow-your-arcade-profitability), [Loop TV](https://www.loop.tv/learn/how-to-increase-arcade-revenue-with-digital-signage)).

**Decisões**

- **Lista vertical, na ordem em que os slides passam.** Cada linha tem:
  - uma miniatura;
  - o tempo em segundos, com botões − e +;
  - botões ↑ ↓ para mudar a ordem;
  - um botão ✕ para remover.
- **Arrastar a linha também reordena.** Os botões ↑ ↓ são a alternativa de teclado (WCAG 2.5.7), e o foco fica no slide movido.
- **Tempo entre 2 e 60 segundos.** Padrão de 8 segundos. "Same time for every slide" ajusta todos de uma vez.
- **Fotos do usuário:** são encaixadas em 1920 × 1080. Perto de 16:9, ocupam a tela inteira. Em outros formatos, aparecem inteiras com bordas pretas, sem cortar nada.
- **Slides prontos:** são imagens feitas para cada cor de tema, em `assets/slideshow/<tema>-<tipo>-<n>.jpg` (1600 × 900). São 3 tipos: "Recharge fast", "Check your balance" e "Tap your card". Vermelho, verde e roxo têm 2 versões de cada; azul e amarelo, 1. O slide guarda só o tipo e a versão, então ao trocar o tema ele passa a usar a imagem da nova cor. A playlist começa com um de cada tipo. Os textos das imagens são em inglês.
- **Prévia ao vivo:** toca a playlist com o tempo de cada slide, com barra de progresso e botão de pausa. O simulador 3D mostra o mesmo slideshow na tela de cima do quiosque.
- **No ZIP:** pasta `slideshow/` com `01.jpg`, `02.jpg`… e um `playlist.json` com o arquivo e os segundos de cada slide.

## Products step (Basic mode, step 4)

What the Select Product screen needed, and where each choice comes from.

- **Up to 6 products, one list.** Kiosk guidance favors a short menu focused on the items people buy most, with big, well-spaced buttons. One column holds up to 3 products; 4 to 6 use two columns of buttons (up to 400 × 316 px on the 1080 × 1920 screen, centred with room around them).
- **Reordering works three ways.** Drag-and-drop alone is a known accessibility risk (GitHub's accessibility team calls it a high-risk pattern), so every row also has Move up / Move down buttons. Focus stays on the moved product's button, and the new position is announced in the status line. Dragging reuses the Slideshow and layers-panel motion.
- **Price fields follow design-system money-field patterns** (Shopify Polaris, Pega). A text field with a decimal keyboard instead of a number input. Typing is not reformatted; the price is formatted when the field is left. "10", "10,5", "1.250,00" and "1,250.00" are all understood. The current price stays when what was typed is not a price, and a specific message says why. The currency symbol sits inside the field (before or after, as it will on the kiosk), and the field's accessible name includes it.
- **Currency.** Presets for $, R$, €, MX$ and £ with the usual symbol position and decimal mark, plus "Other" for any symbol. A live example ("R$ 1.250,00") shows the result.
- **Colors.** Six vivid hues on the far side of the color wheel from the look's background, 45° apart, so they stand out from it and from each other. Each one is made lighter (dark looks) or deeper (light looks) until its text reads at 4.5:1 or more (WCAG 1.4.3) and the button stands out from the background at 3:1 or more (WCAG 1.4.11). A new product gets a color no other product has.
- **Undo instead of a confirmation** when a product is removed.

## Navigation without Next (Basic mode)

There are no Next and Back buttons. The step bar at the top moves both ways, and step 1 goes on by itself.

What the research says:

- **Auto-advance fits only single-answer steps.** Survey studies of auto-advance found mixed results: some show less effort, some harm, some no difference ([Survey Practice](https://www.surveypractice.org/article/6381.pdf)). Form-design guidance warns against moving people on without a clear action ([Pearson](https://www.pearson.com/accessibility-guidelines/understandable-principle/on-input.html)).
- **WCAG 3.2.2 (On Input):** a change of page caused by picking an option must be announced beforehand ([W3C](https://www.w3.org/WAI/WCAG21/Understanding/on-input)).
- **Clickable steps:** Baymard finds people try to click earlier steps in a progress indicator and get stuck when they can't, so the steps should be links. The indicator must also match the real steps one to one ([Baymard](https://baymard.com/blog/progress-indicator-ui-ux)).
- **Non-linear steppers:** Material's stepper guidance allows steps in any order when nothing forces an order ([Material Design](https://m1.material.io/components/steppers.html), [MUI](https://v4.mui.com/components/steppers/)).

Decisions:

- **Step 1 (Choose a look)** is one choice, so a click goes straight to step 2. There is a 350 ms pause so the tick on the card is seen (none with reduced motion), and the lead text says this will happen (WCAG 3.2.2).
  - Arrow keys only move the choice. Space or Enter confirms it and goes on, so a keyboard user can look through the cards without leaving the page.
- **Steps 2 to 5** have several controls each, and the person decides when they are done. They do not auto-advance.
  - The step after the current one is marked in the bar (dashed accent border and →).
  - Each page's lead text names it ("click **4 Products** in the steps at the top").
- **Any step can be clicked**, back or forward, as soon as a look is chosen. Before that, steps 2 to 6 are disabled and say "Choose a look first".
  - The steps are keyboard buttons (Enter or Space) with labels like "Go on to step 3: Adjust".
- **The project changes only on the way into step 6**, whichever way the person gets there. That is when "Applying your look…" runs and every screen is written. Products waits for the same moment.
- **A thin progress line** under the steps fills as the person moves on.
- **The bottom bar shows only on step 6**, for the Download button. Short messages ("Slide 2 is on the display") float at the bottom and fade after 4 seconds; screen readers still hear them (`role=status`).

Sources:
- Smashing Magazine, accessible list reordering: https://www.smashingmagazine.com/2018/01/dragon-drop-accessible-list-reordering/
- GitHub, challenges of an accessible sortable list: https://github.blog/engineering/user-experience/exploring-the-challenges-in-creating-an-accessible-sortable-list-drag-and-drop/
- Primer, drag and drop: https://primer.style/accessibility/patterns/drag-and-drop
- Shopify Polaris, money field: https://shopify.dev/docs/api/app-home/polaris-web-components/forms/money-field
- Pega, currency input: https://design.pega.com/components/form-controls/currency-input/
- AVIXA, kiosk UX/UI checklist: https://xchange.avixa.org/posts/kiosk-ux-ui-design-checklist
- Acrelec, 10 guiding principles for kiosk UX: https://acrelec.com/wp-content/uploads/2024/03/10-Guiding-Principles-for-Kiosk-UX_2024.pdf
