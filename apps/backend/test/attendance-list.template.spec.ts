import * as fs from 'fs';
import * as path from 'path';
import Handlebars from 'handlebars';

const TEMPLATE_PATH = path.join(__dirname, '..', 'src', 'certificates', 'templates', 'attendance-list.html');
const source = fs.readFileSync(TEMPLATE_PATH, 'utf-8');
const tpl = Handlebars.compile(source);

const base = {
  companyName: 'CMPC Celulose',
  courseName: 'Direção Defensiva',
  date: '02/12/2026',
  location: 'Guaíba/RS',
  theoryHours: '8 horas',
  instructorName: 'Carlos Souza',
  simLogoDataUrl: 'data:image/png;base64,AAAA',
  items: ['Freios', 'Legislação'],
  rows: [{ number: 1, name: 'Ana', signatureUrl: null as string | null }],
};

describe('attendance-list.html', () => {
  it('só usa saída escapada ({{ }}), nunca {{{ }}}', () => {
    expect(source).not.toContain('{{{');
  });

  it('escapa itens do conteúdo abordado', () => {
    const html = tpl({ ...base, items: ['<b>Freios</b> & ABS'] });
    expect(html).toContain('&lt;b&gt;Freios&lt;/b&gt; &amp; ABS');
    expect(html).not.toContain('<b>Freios');
  });

  it('escapa o nome do participante', () => {
    const html = tpl({ ...base, rows: [{ number: 1, name: 'Ana "Zé" <x>', signatureUrl: null }] });
    expect(html).not.toContain('<x>');
    expect(html).toContain('Ana &quot;Zé&quot; &lt;x&gt;');
  });

  it('linha com assinatura leva <img> com o src; sem assinatura não leva', () => {
    const rows = [
      { number: 1, name: 'Com Assinatura', signatureUrl: 'https://x/sig.png?token=1&x=2' },
      { number: 2, name: 'Sem Assinatura', signatureUrl: null },
    ];
    const html = tpl({ ...base, rows });
    const body = html.slice(html.indexOf('<tbody'));
    const trs = body.split('<tr').slice(1);
    expect(trs).toHaveLength(2);
    expect(trs[0]).toContain('<img');
    expect(trs[0]).toContain('src="https://x/sig.png?token&#x3D;1&amp;x&#x3D;2"');
    expect(trs[1]).not.toContain('<img');
  });

  it('colunas Nº, Nome e Assinatura, sem CPF', () => {
    const html = tpl(base);
    expect(html).toContain('Nº');
    expect(html).toContain('Nome');
    expect(html).toContain('Assinatura');
    expect(html).not.toContain('CPF');
  });

  it('repete o cabeçalho da tabela e não quebra linha no meio', () => {
    expect(source).toContain('display: table-header-group');
    expect(source).toContain('break-inside: avoid');
  });

  it('sem itens não mostra "Conteúdo abordado"; com itens mostra', () => {
    expect(tpl({ ...base, items: [] })).not.toContain('Conteúdo abordado');
    expect(tpl(base)).toContain('Conteúdo abordado');
  });

  it('mostra empresa, curso, data, local, carga horária e instrutor', () => {
    const html = tpl(base);
    for (const text of ['CMPC Celulose', 'Direção Defensiva', '02/12/2026', 'Guaíba/RS', '8 horas', 'Carlos Souza']) {
      expect(html).toContain(text);
    }
    expect(html).toContain('Lista de Presença');
  });

  it('omite o instrutor quando não há responsável', () => {
    expect(tpl({ ...base, instructorName: null })).not.toContain('Instrutor');
  });
});
