# App Lilac&Co

Contexto para o Claude trabalhar neste projeto. Leia antes de qualquer alteração.

## Quem usa e para quê
- Loja **Lilac&Co** (maquiagem e acessórios) da **Laís**, em Valença do Piauí. Uma loja só.
- Quem cuida do projeto é o **Romeu**. Responda sempre em português do Brasil, de forma simples e direta (ele não é programador).
- O app é para a equipe: consultar produto e preço, montar a sacola da cliente e mandar pelo WhatsApp, fichas de clientes, encomendas ao fornecedor, metas e caixa.
- Modelo: app da Farmácia Mais Popular (repositório `Farmaciapopularpi/consulta-preco`).

## Como o projeto funciona
- **Site estático (PWA)** em `index.html` (HTML + CSS + JavaScript juntos), publicado pelo GitHub Pages: https://lilaceco.github.io/lilac-app/ (repositório `lilaceco/lilac-app`, branch `main`, pasta raiz). Publicar = commit + push na `main`; o site atualiza em ~1 minuto. Sem build, sem framework, sem dependências locais.
- `manifest.webmanifest` + `sw.js` + `icons/` = instalação no celular (iPhone pelo Safari; Android pelo Chrome, APK com Capacitor na Fase 4).
- `sw.js` busca sempre a versão nova na rede e só usa a cópia salva sem internet. Ao mudar a lista `BASE` ou a estratégia, troque o nome do `CACHE`.
- **Banco: Supabase**, projeto `lilac-app` (ref `jvblgajairmfnkcoeidp`, São Paulo, plano Free), na organização **Lilac&Co**.
  - Essa organização fica na conta do Supabase que entra **pelo GitHub**, que não é a mesma conta da farmácia. O conector do Supabase do Claude só enxerga a conta da farmácia, então o SQL da Lilac roda pelo painel (SQL Editor) no navegador: https://supabase.com/dashboard/project/jvblgajairmfnkcoeidp
  - Endereço e chave pública ficam em `SUPA_URL` / `SUPA_KEY` no `index.html`. Se ficarem vazios, o app entra em **modo demonstração** (dados só no aparelho).
  - `supabase/001_login_equipe.sql` e `002_produtos.sql` já foram aplicados em 14/12/2026. A lista do Softcom de 11/12/2026 (2.426 produtos) já está publicada.
  - Produtos: a base inteira vai para o aparelho (`get_base`, guardada no IndexedDB) e só é baixada de novo quando `baseAt` muda. Fotos ficam em `produto_fotos` (JPEG reduzido, ~800 px) e chegam uma a uma (`get_foto`). Promoção = `promo` + `promo_ini`/`promo_fim` (vale só dentro das datas, fuso America/Fortaleza).
  - A importação (Menu › Produtos e preços) lê .xlsx/.csv/.md e procura as colunas pelo nome. Produto que some da lista fica `ativo = false` (guarda foto e promoção).
  - SQL em `supabase/` (um arquivo por etapa, na ordem). Tabelas com RLS ligado e sem políticas; o app só chama funções `security definer` que conferem o token (`_sessao`). **Nunca** desligue o RLS nem dê acesso direto às tabelas.
  - Perfis: `admin` (administradora) e `vendedora`. Login por usuário e senha (bcrypt), sessão de 30 dias.

## Regras dos produtos (decididas pelo Romeu)
- Fonte: relatório "Exibir Estoque" do Softcom (`BANCO DE DADOS - PRODUTOS/` na pasta acima).
- O app usa a coluna **Código** (é o que aparece na tela).
- **Referência**: fica ligada ao código para a busca e o leitor acharem o produto, mas **nunca aparece na tela**. As referências de 12 dígitos que começam com 789/790 são o código de barras EAN-13 sem o último dígito: a busca precisa aceitar os 13 dígitos lidos pela câmera.
- **Mercadoria** = descrição. **Preço venda** entra no banco.
- **Preço compra NÃO vai para o banco. Estoque NÃO é usado** nas telas de produto. Exceção pedida pelo Romeu em 23/12/2026: a conferência de estoque (item 10) guarda só os números contados.

## Fases
1. Base: login da equipe, tema claro/escuro, barra de atalhos, instalação no celular. **(feita)**
2. Produtos e consulta (importar a lista, código/referência/nome, leitor, fotos, promoções). **(feita)**
3. Vendas e clientes (sacola, WhatsApp, fichas, encomendas com aviso de chegada). **(feita; SQL `003_clientes_vendas.sql` aplicado em 14/12/2026)**
   - Sacola fica no aparelho (`lilac_sacola_v1`); "Registrar venda" grava em `pedidos` (status `venda`, com pagamento PIX/cartão/dinheiro); "Guardar como orçamento" grava status `orcamento`. O total é recalculado no banco.
   - WhatsApp: texto pelo link wa.me (com o número da cliente, se tiver) e "Imagem do pedido" (PNG com logo, fotos e total, para compartilhar).
   - Clientes: WhatsApp guardado só com números e 55 na frente; aniversário em dia/mês (+ ano opcional). Só a administradora remove cliente (fica `ativo = false`).
   - Encomendas: uma linha por produto, agrupadas por fornecedor; situações pedido → chegou → entregue (ou cancelada); "avisar" abre o WhatsApp da cliente e marca `avisado_em`.
4. Gestão e extras (início com vendas e metas, caixa do dia, novidades, vitrine pública, APK). **(feita; SQL `004_gestao_vitrine.sql` aplicado em 14/12/2026)**
   - Metas em `metas` (periodo `AAAA-MM`, colaborador_id 0 = loja); só a administradora define. `painel_vendas` soma as vendas (status `venda`) no fuso America/Fortaleza.
   - Caixa do dia em `caixa`: a equipe digita o que entrou de verdade (PIX, cartão, dinheiro); o app compara com as vendas registradas e mostra a diferença. Histórico só para a administradora.
   - Novidades: lista `NOVIDADES` no `index.html`; aparece uma vez por versão (`lilac_novidades` no aparelho). Ao lançar algo novo, aumentar `versao` e trocar os cartões.
   - Vitrine pública: `vitrine.html` (sem login). Só aparecem produtos com `na_vitrine = true` (a administradora liga em Consultar › produto › "Mostrar na vitrine"). O botão "Quero esse" só aparece com o WhatsApp da loja cadastrado (Menu › Vitrine para clientes). Funções públicas: `vitrine_listar()` e `vitrine_foto(codigo)` — nunca expor referência nem nada fora da vitrine.
   - APK: pasta `android-app/` + `.github/workflows/android-apk.yml` (Capacitor, abre o site oficial). Gera sozinho quando algo em `android-app/` muda; sai em Releases → "App Android". Chave de assinatura própria da Lilac (CN "Lilac e Co") em `debug.keystore.b64`.

5. Validades / pré-vencidos (só a Lilac, uma loja). **(SQL `005_validades.sql` aplicado em 14/12/2026)**
   - Não é controle de estoque: é a contagem do que está perto de vencer. Tabelas `validades` (qtd restante) e `validade_baixas` (motivo: vendido, trocado, transferido, descartado).
   - Validade digitada em mês/ano vira o último dia do mês (`so_mes = true`); com dia, fica a data exata. Mesmo código + validade + lote soma a quantidade.
   - Faixas: vencido, até 30, 31–60, 61–90, mais de 90 dias. Valores sempre pelo **preço de venda** (não temos preço de compra).
   - Todas lançam e dão baixa; apagar lançamento só a administradora ou quem lançou, e só sem baixa. Relatório do mês só para a administradora.
   - Início: aviso "N produtos vencem este mês" e lembrete de segunda-feira ("Conferido" guarda `lilac_prateleira` no aparelho).
   - Exportar: Excel (SheetJS) e PDF (jsPDF pela CDN), com botão de compartilhar (WhatsApp) no celular/APK.
   - O leitor de código pode ser usado por outras telas com `LEITOR_CB` (recebe o produto lido em vez de abrir a tela do produto).

6. Escala, folgas e metas por pessoa. **(SQL `006_escala_metas.sql` aplicado em 14/12/2026)**
   - **Privacidade:** o repositório é público. Nomes da equipe, logins, escalas e metas nunca vão para o GitHub: ficam em `supabase/privado/` (no .gitignore) e são aplicados direto no Supabase.
   - `pessoas` = nomes usados nos relatórios da loja (campo `funcao`: Vendedora, Gerente). Cada conta tem `pessoa_id` (Equipe › editar › "Nome na escala"; ao aprovar um pedido de acesso o app sugere o nome pelo nome da conta).
   - `escala` (pessoa, dia, folga, entrada, intervalo, saída). Turnos de dezembro: 08:00–11:00/13:00–18:24, 08:36–13:00/15:00–19:00, 08:00–12:24/14:30–18:30. Sábados sem horário no documento (ficam "trabalha · horário não informado"); domingos folga geral.
   - Metas: `metas_semana` (pessoa_id 0 = loja) e `metas_pessoa` (mês). A gerente não tem meta individual.
   - Início: cartão "Seu dia" (folga, horário, quanto falta para o intervalo/saída, meta da semana). Menu › Escala e folgas mostra quem trabalha em cada dia; a administradora edita.
   - Para um mês novo: receber os documentos e gerar o SQL igual ao de dezembro (ou ajustar dia a dia pela tela).

7. Vendas do Softcom e tabloide. **(SQL `007_vendas_softcom.sql` aplicado em 14/12/2026; dados em `supabase/privado/007_dados_softcom_promo.sql`)**
   - As vendas de verdade estão no Softcom. A administradora importa no fim do dia o PDF "Gerente Vendas - Vendedor" (Data Inicial = dia 01 do mês) em Metas e caixa › Importar. O app lê o PDF no aparelho (pdf.js pela CDN), confere a soma com o "Total Valor Vendas" e guarda um retrato do mês por dia em `vendas_softcom` (o do mesmo dia é substituído).
   - Nome do Softcom → `pessoas.nome_softcom` (a linha "LILAC&CO" = loja, sem vendedora). Mês = último retrato; semana e dia = diferença entre retratos (precisa do retrato do dia anterior ao início da semana; dia 01 parte do zero). Sem retrato no mês, o painel volta a usar as vendas registradas no app.
   - Tabloide de 14/12: 51 produtos em promoção até 31/12/2026 (o cód. 5211 não estava na lista de produtos). Feito por SQL; um próximo tabloide pode virar tela de importação.

8. Privacidade das vendas. **(SQL `008_privacidade_vendas.sql` aplicado em 14/12/2026)**
   - **Regra do Romeu:** cada vendedora vê só as próprias vendas e a própria meta. Vendas e meta da loja, vendas das outras e o caixa do dia: só administradoras e a gerente (`pessoas.funcao = 'Gerente'`), decidido por `_ve_tudo()` no banco.
   - `painel_vendas` é o filtro; o painel completo ficou em `_painel_vendas_loja` (interna, o app não chama). `caixa_dia`/`caixa_fechar` filtram e chamam `_caixa_dia_loja`/`_caixa_fechar_loja`. **Ao mudar o painel completo, altere `_painel_vendas_loja`, nunca recrie `painel_vendas` com o corpo antigo** (isso desfaria a regra).
   - Na tela, a vendedora vê "Minha meta" (Início e Menu) sem os cartões de Softcom, semana da loja e caixa.

9. Aniversariantes, promoções por tabloide e central de importação. **(SQL `009_aniversarios_tabloides_importacoes.sql` aplicado em 15/12/2026)**
   - Aniversariantes: `aniv_mes` (um responsável por mês + mimo + mensagem com {nome}/{mimo}) e `aniv_contatos`. Só a responsável do mês, administradoras e gerente veem a lista (`_pode_aniv`); só administradoras e gerente definem (Menu › Equipe, que a gerente também abre, só nessa parte). Depois de "Registrar venda" para cliente sem aniversário, o app pergunta a data.
   - Promoções: `produtos.promo_nome` = nome do tabloide (10º item do `get_base`). Tela Menu › Promoções ativas e cartão no Início.
   - Menu › Importar arquivos (administradoras): vendas do Softcom, lista de produtos, tabloide (PDF das etiquetas), escala, folgas e meta (PDFs no modelo de dezembro/2026, lidos pela posição do texto com pdf.js). Sempre prévia antes de gravar; histórico em `importacoes`. Nomes novos na escala/meta viram `pessoas` (`_pessoa_por_nome`).
   - Escala lida pelo contexto (25/12/2026): `lerEscala` classifica cada texto (nome, data, dia da semana, horário, folga, aviso) e descobre se as colunas são pessoas (modelo de janeiro/2027) ou dias (modelo de dezembro/2026). Avisos fora da tabela (férias, feriado, compensação, domingos) viram folga e podem ser desmarcados na prévia; o que não for entendido aparece em "Confira antes de importar". Os cartões Escala e Folgas aceitam o arquivo um do outro. Ao mexer, repetir o teste com os PDFs em `_teste/` (dezembro = 99 dias de trabalho; janeiro = 96 casas + avisos).
   - Clientes do Softcom (SQL `010_clientes_softcom.sql`, 15/12/2026): PDF "Clientes Listagem" lido pela posição (código, nome, fone; Endereço; CNPJ/CPF). `clientes.cpf` (mostrado mascarado), `endereco`, `cod_softcom`. Liga por CPF → código do Softcom → WhatsApp; cliente que já existe só ganha o que falta (nunca muda nome, aniversário, tom, observações). Telefone de 10 dígitos de celular ganha o 9; "0000000000" vira sem WhatsApp. 
   - Aniversários do Softcom (SQL `011_aniversarios_softcom.sql`, 17/12/2026): PDF "Clientes Data Nascimento" (Mês: TODOS), colunas por posição (nome x<330, fone 330–400, vendedor, data x≥495); confere com "Nº Clientes". Liga pelo WhatsApp e depois pelo nome (`_nome_chave`: sem acento, maiúsculas) só se a cliente não tiver aniversário ou tiver o mesmo dia/mês; senão entra cliente nova. Só preenche aniversário e WhatsApp que faltam. Ano fora de 1900–ano atual vira sem ano. A coluna Vendedor é ignorada.
   - Chamar de novo (SQL `015_aniversario_chamar_de_novo.sql`, pedido em 29/12/2026): **só administradoras** (`_sessao(token, true)`; a gerente e a responsável do mês não veem). Abas em Clientes › Aniversariantes: Chamar de novo, Já vieram, Sem telefone, Ainda vão fazer, Não quer contato (`sitAniv`). No máximo 2 chamadas; "Não quer contato" vale para todos os meses; prazo do cupom em `aniv_mes.cupom_ate`.
   - Compras por cliente: PDF "Gerente Vendas - Clientes" (`lerCompras`, pela posição do texto; o pdftotext embaralha os valores). Guarda só código e nome em `compras_softcom`, sem valores. Liga pelo código do Softcom e depois pelo nome (cortado em 37 letras no relatório). Comprar não prova que usou o cupom: "Usou o cupom" é marcado à mão.

10. Conferência de estoque. **(SQL `012_conferencia_estoque.sql` aplicado em 23/12/2026)**
   - Decisões do Romeu: físico primeiro e travado; 15 produtos por pessoa por semana (segunda a sábado), sem repetir entre elas; gerente ou administradoras preenchem o número do Softcom; a funcionária **nunca** vê o sistema nem a diferença; só administradoras montam lista com produtos escolhidos e a pessoa; PDF para gerente e administradoras.
   - O filtro é no banco: `conf_minha` não devolve recontagem nem diferença; `_conf_json` só devolve o físico depois do sistema preenchido. Não mandar esses dados "para a tela esconder".
   - `_conf_gerar` monta as listas no primeiro acesso (sem cron), a partir de `config.conf_inicio` (28/12/2026). Conta quem está ativa e não é `_ve_tudo`; de folga até sábado fica de fora. Ordem: menos contados, já deram diferença, promoção, mais caros. Não contado no prazo = `encerrado = 'prazo'` e volta para a fila.
   - Diferença gera recontagem para outra pessoa (sem avisar que é). `conf_liberar` refaz a contagem e guarda os números antigos em `conf_liberacoes`.
   - Editar contagem (SQL `014_corrigir_conferencia.sql`, pedido em 28/12/2026): só administradoras corrigem físico e sistema, depois do sistema preenchido (`admin_conf_corrigir`). Os números antigos ficam em `conf_correcoes`. Passou a bater = recontagem não feita é cancelada; passou a dar diferença = `_conf_recontar` pede uma.
   - Avisos no Início (`avisoConf`) pelo horário da `escala`; só com o app aberto. Dia sem horário (sábados) = aviso o dia todo. Cada mês precisa da escala importada.
   - Cuidado com ids repetidos no `index.html`: tela escondida com o mesmo id de um modal quebra o modal (aconteceu com `esLista`).

11. Ponto (controle interno, 25/12/2026). **(SQL `013_ponto.sql` aplicado em 25/12/2026)**
   - Decisões do Romeu: raio de 20 m; a gerente não bate (cargo de confiança), só confere e baixa o relatório; administradoras também não batem, mas gravam o local, aprovam e corrigem. Quatro batidas comparadas com a `escala`, tolerância de 10 min.
   - Digital/rosto = WebAuthn do próprio celular (só ES256). O celular assina um desafio de uso único e o banco confere a assinatura em `_p256_confere` (conta P-256 em plpgsql, sem Edge Function). Só aceita as origens em `ponto_config.origens`; se o endereço do site mudar, atualize ali e todas recadastram o celular.
   - Um celular por pessoa: o primeiro vale na hora, a troca precisa de aprovação. O APK não serve para o ponto (WebView sem WebAuthn): instalar pelo Safari ou Chrome.
   - Nada é apagado: correção exige motivo e o horário original fica em `ponto_ajustes`. Guardamos distância e precisão, nunca as coordenadas da colaboradora. As coordenadas da loja ficam só no banco.
   - Desligado enquanto `ponto_config.inicio` for vazio; `participantes` limita a quem está testando. Regra única na tela: `diaPonto()`.
   - Avisos só com o app aberto. Próxima etapa: notificação com o app fechado (web push).

## Visual
- Liquid Glass: fundo com luzes lilás e rosa-nude, cartões de vidro fosco, cartão escuro de destaque, barra de atalhos flutuante (celular) e menu lateral (computador, a partir de 900 px).
- Cores provisórias até chegar o logo: lilás `#5B3FB0`/`#8B6CD9`, rosa-nude `#F5CDBF`, dourado `#C9A24D`. Fontes: DM Serif Display (títulos) e DM Sans.
- Prévia das telas: https://claude.ai/artifact/B38J6c1LjRJCnV2LuvWPHv

## Regras de trabalho com o Romeu
- **Antes de mudar o visual ou o funcionamento, mostre uma prévia/explicação e espere ele aprovar.**
- Teste a lógica antes de entregar.
- Não coloque senhas, chaves secretas ou dados de clientes no código (a chave pública do Supabase pode).
- Commit e push só quando ele pedir.
