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
- Nada muda no projeto até o "Next" do passo 2. Se já existe um design nas telas, uma pergunta em linguagem simples confirma antes de substituir.
- Os atalhos do editor (Ctrl+Z, letras de ferramenta) ficam desligados no Básico, para uma tecla apertada sem querer não mexer numa tela que a pessoa não está vendo.
- "Go to screen" na checagem de export e o link "Change a detail in Advanced mode" levam ao Avançado.

**Modo Avançado**: o editor completo de antes, sem mudanças. Os dois modos usam as mesmas funções
(`applyTheme`, a checagem de export), então um tema começado num modo abre igual no outro.
O modo escolhido fica salvo no navegador (`tb_mode`).

## Próximos passos sugeridos

- Testar com 3 a 5 pessoas do público real (operadores de loja). A literatura avisa que diretrizes nem sempre funcionam na prática sem teste com o público.
- A checagem de export mostra avisos técnicos ("text shrunk to 77%") mesmo nos temas prontos. Para o Básico, vale resumir isso ou corrigir o tamanho dos textos nos temas.
- Envio do logo da loja no passo 2, se os temas ganharem um lugar para ele.
