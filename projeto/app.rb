require 'sinatra'
require 'sqlite3'
require 'json'
require 'base64'

# Abre a base de dados SQLite e ativa as regras das chaves estrangeiras.
DB = SQLite3::Database.new('biblioteca.db')
DB.results_as_hash = true
DB.execute('PRAGMA foreign_keys = ON')

# Cria as tabelas se ainda não existirem. Os livros pertencem a autores
# e os empréstimos estão associados a livros.
DB.execute <<~SQL
  CREATE TABLE IF NOT EXISTS autores (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    nome TEXT NOT NULL,
    nacionalidade TEXT
  )
SQL
DB.execute <<~SQL
  CREATE TABLE IF NOT EXISTS livros (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    titulo TEXT NOT NULL,
    ano INTEGER,
    autor_id INTEGER NOT NULL REFERENCES autores(id)
  )
SQL
DB.execute <<~SQL
  CREATE TABLE IF NOT EXISTS emprestimos (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    leitor TEXT NOT NULL,
    livro_id INTEGER NOT NULL REFERENCES livros(id),
    data_emprestimo TEXT NOT NULL,
    data_devolucao TEXT
  )
SQL

RECURSOS = {
  'autores' => %w[nome nacionalidade],
  'livros' => %w[titulo ano autor_id],
  'emprestimos' => %w[leitor livro_id data_emprestimo data_devolucao]
}.freeze

# Protege os pedidos da API com autenticação Basic.
# A página inicial fica pública; os pedidos da API exigem credenciais.
before do
  if request.path_info != '/'
  auth = request.env['HTTP_AUTHORIZATION'].to_s
  username, password = auth.start_with?('Basic ') ? Base64.decode64(auth[6..]).split(':', 2) : []
  unless username == 'aluno' && password == '12345'
    response['WWW-Authenticate'] = 'Basic realm="Biblioteca API"'
    halt 401, { erro: 'Autenticação necessária' }.to_json
  end
    content_type :json
  end
end

# Mostra uma página para experimentar a API no navegador.
get '/' do
  content_type :html
  <<~HTML
    <!doctype html>
    <html lang="pt">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>Biblioteca API</title>
      <style>
        body{font:16px Arial,sans-serif;max-width:850px;margin:36px auto;padding:0 18px;color:#243044;background:#f5f7fb}
        main{background:white;padding:24px;border-radius:12px;box-shadow:0 3px 18px #18243a12}
        h1{margin-top:0}label{display:block;font-weight:bold;margin:14px 0 6px}
        input,select,textarea,button{font:inherit;padding:10px;border:1px solid #bdc7d5;border-radius:6px}
        input,select,textarea{box-sizing:border-box;width:100%}textarea{height:150px;font-family:Consolas,monospace}
        .row{display:grid;grid-template-columns:1fr 1fr;gap:12px}button{margin-top:16px;background:#2459c4;color:white;border:0;cursor:pointer}
        pre{white-space:pre-wrap;overflow-wrap:anywhere;background:#101827;color:#dce8ff;padding:16px;border-radius:8px;min-height:45px}
        small{color:#58677c}
      </style>
    </head>
    <body><main>
      <h1>Biblioteca API</h1>
      <p>Usa esta página para experimentar os pedidos CRUD da API. A API continua protegida por Basic Auth.</p>
      <div class="row">
        <div><label for="user">Utilizador</label><input id="user" value="aluno"></div>
        <div><label for="password">Palavra-passe</label><input id="password" type="password" value="12345"></div>
      </div>
      <div class="row">
        <div><label for="resource">Recurso</label><select id="resource"><option value="autores">Autores</option><option value="livros">Livros</option><option value="emprestimos">Empréstimos</option></select></div>
        <div><label for="method">Método HTTP</label><select id="method"><option>GET</option><option>POST</option><option>PUT</option><option>DELETE</option></select></div>
      </div>
      <label for="id">ID (deixa vazio para listar ou criar)</label><input id="id" placeholder="Ex.: 1">
      <label for="body">Corpo JSON (usado em POST e PUT)</label>
      <textarea id="body" spellcheck="false"></textarea>
      <small>Livros precisam de autor_id existente; empréstimos precisam de livro_id existente. As datas usam AAAA-MM-DD.</small><br>
      <button id="send">Enviar pedido</button>
      <h2>Resposta</h2><pre id="result">Ainda não foi enviado nenhum pedido.</pre>
    </main>
    <script>
      const exemplos = {
        autores: {nome:"José Saramago", nacionalidade:"Portuguesa"},
        livros: {titulo:"A Viagem do Elefante", ano:2008, autor_id:1},
        emprestimos: {leitor:"Ana Silva", livro_id:1, data_emprestimo:"2026-11-30", data_devolucao:null}
      };
      const recurso = document.querySelector('#resource');
      const corpo = document.querySelector('#body');
      const id = document.querySelector('#id');
      function atualizaExemplo(){ corpo.value = JSON.stringify(exemplos[recurso.value], null, 2); }
      recurso.addEventListener('change', atualizaExemplo);
      atualizaExemplo();
      document.querySelector('#send').addEventListener('click', async () => {
        const metodo = document.querySelector('#method').value;
        const itemId = id.value.trim();
        if ((metodo === 'PUT' || metodo === 'DELETE') && !itemId) { alert('Indica o ID para atualizar ou apagar.'); return; }
        const url = '/api/' + recurso.value + ((metodo === 'GET' && itemId) || metodo === 'PUT' || metodo === 'DELETE' ? '/' + itemId : '');
        const user = document.querySelector('#user').value;
        const password = document.querySelector('#password').value;
        const options = {method: metodo, headers: {'Authorization': 'Basic ' + btoa(user + ':' + password)}};
        if (metodo === 'POST' || metodo === 'PUT') {
          options.headers['Content-Type'] = 'application/json';
          options.body = corpo.value;
        }
        const output = document.querySelector('#result');
        try {
          const response = await fetch(url, options);
          const text = await response.text();
          output.textContent = 'HTTP ' + response.status + (text ? '\\n' + text : ' — sem conteúdo');
        } catch (error) { output.textContent = 'Não foi possível contactar a API: ' + error; }
      });
    </script></body></html>
  HTML
end

# Confirma que o recurso existe antes de o usar numa consulta SQL.
def recurso(nome)
  RECURSOS[nome] || halt(404, { erro: 'Recurso não encontrado' }.to_json)
end

# Lê o JSON enviado pelo cliente e trata erros de formato.
def ler_json
  JSON.parse(request.body.read)
rescue JSON::ParserError
  halt 400, { erro: 'JSON inválido' }.to_json
end

# Converte uma linha da base de dados num objeto com os campos do recurso.
def mostrar(linha, campos)
  campos.each_with_object({ id: linha['id'] }) { |campo, obj| obj[campo] = linha[campo] }
end

# GET /api/autores: devolve a coleção de registos.
get '/api/:recurso' do
  campos = recurso(params[:recurso])
  DB.execute("SELECT * FROM #{params[:recurso]}").map { |linha| mostrar(linha, campos) }.to_json
end

# POST /api/autores: cria um novo registo.
post '/api/:recurso' do
  nome = params[:recurso]
  campos = recurso(nome)
  dados = ler_json
  valores = campos.map { |campo| dados[campo] }
  sql = "INSERT INTO #{nome} (#{campos.join(',')}) VALUES (#{(['?'] * campos.length).join(',')})"
  DB.execute(sql, valores)
  id = DB.last_insert_row_id
  response.status = 201
  response['Location'] = "/api/#{nome}/#{id}"
  mostrar(DB.get_first_row("SELECT * FROM #{nome} WHERE id = ?", id), campos).to_json
end

# GET /api/autores/1: procura um registo pelo ID.
get '/api/:recurso/:id' do
  campos = recurso(params[:recurso])
  linha = DB.get_first_row("SELECT * FROM #{params[:recurso]} WHERE id = ?", params[:id])
  halt 404, { erro: 'ID não encontrado' }.to_json unless linha
  mostrar(linha, campos).to_json
end

# PUT /api/autores/1: atualiza um registo existente.
put '/api/:recurso/:id' do
  nome = params[:recurso]
  campos = recurso(nome)
  dados = ler_json
  valores = campos.map { |campo| dados[campo] }
  sets = campos.map { |campo| "#{campo} = ?" }.join(', ')
  DB.execute("UPDATE #{nome} SET #{sets} WHERE id = ?", valores + [params[:id]])
  halt 404, { erro: 'ID não encontrado' }.to_json if DB.changes.zero?
  mostrar(DB.get_first_row("SELECT * FROM #{nome} WHERE id = ?", params[:id]), campos).to_json
end

# DELETE /api/autores/1: apaga um registo pelo ID.
delete '/api/:recurso/:id' do
  recurso(params[:recurso])
  DB.execute("DELETE FROM #{params[:recurso]} WHERE id = ?", params[:id])
  halt 404, { erro: 'ID não encontrado' }.to_json if DB.changes.zero?
  status 204
  body ''
end

# Devolve um erro claro quando os dados violam uma regra da base de dados,
# por exemplo ao apagar um autor que ainda tem livros associados.
error SQLite3::ConstraintException do
  status 400
  { erro: 'Dados inválidos ou recurso ainda relacionado' }.to_json
end

# Inicia o servidor local na porta 5000.
set :port, 5000
