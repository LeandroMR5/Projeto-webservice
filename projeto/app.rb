require 'sinatra'
require 'sqlite3'
require 'json'
require 'base64'

# Abre uma base de dados propria para o hospital.
DB = SQLite3::Database.new('hospital.db')
DB.results_as_hash = true
DB.execute('PRAGMA foreign_keys = ON')

# Cria as tabelas e liga consultas aos respetivos pacientes e medicos.
DB.execute <<~SQL
  CREATE TABLE IF NOT EXISTS pacientes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    nome TEXT NOT NULL,
    data_nascimento TEXT,
    telefone TEXT
  )
SQL
DB.execute <<~SQL
  CREATE TABLE IF NOT EXISTS medicos (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    nome TEXT NOT NULL,
    especialidade TEXT NOT NULL
  )
SQL
DB.execute <<~SQL
  CREATE TABLE IF NOT EXISTS consultas (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    paciente_id INTEGER NOT NULL REFERENCES pacientes(id),
    medico_id INTEGER NOT NULL REFERENCES medicos(id),
    data_hora TEXT NOT NULL,
    motivo TEXT,
    estado TEXT NOT NULL DEFAULT 'Agendada'
  )
SQL

# Lista de recursos e campos permitidos pela API.
RECURSOS = {
  'pacientes' => %w[nome data_nascimento telefone],
  'medicos' => %w[nome especialidade],
  'consultas' => %w[paciente_id medico_id data_hora motivo estado]
}.freeze

# Protege os pedidos da API com autenticacao Basic; a pagina inicial fica publica.
before do
  unless request.path_info == '/'
    auth = request.env['HTTP_AUTHORIZATION'].to_s
    utilizador, palavra_passe = auth.start_with?('Basic ') ? Base64.decode64(auth[6..]).split(':', 2) : []
    unless utilizador == 'aluno' && palavra_passe == '12345'
      response['WWW-Authenticate'] = 'Basic realm="Hospital API"'
      halt 401, { erro: 'Autenticacao necessaria' }.to_json
    end
    content_type :json
  end
end

# Pagina simples para simular os pedidos CRUD no navegador.
get '/' do
  content_type :html
  <<~HTML
    <!doctype html>
    <html lang="pt">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>API do Hospital</title>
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
      <h1>API do Hospital</h1>
      <p>Usa esta pagina para testar os pedidos CRUD. A API exige autenticacao.</p>
      <div class="row">
        <div><label for="user">Utilizador</label><input id="user" value="aluno"></div>
        <div><label for="password">Palavra-passe</label><input id="password" type="password" value="12345"></div>
      </div>
      <div class="row">
        <div><label for="resource">Recurso</label><select id="resource"><option value="pacientes">Pacientes</option><option value="medicos">Medicos</option><option value="consultas">Consultas</option></select></div>
        <div><label for="method">Metodo HTTP</label><select id="method"><option>GET</option><option>POST</option><option>PUT</option><option>DELETE</option></select></div>
      </div>
      <label for="id">ID (deixa vazio para listar ou criar)</label><input id="id">
      <label for="body">Corpo JSON (usado em POST e PUT)</label><textarea id="body" spellcheck="false"></textarea>
      <small>Consulta requer paciente_id, medico_id e data_hora. Usa IDs existentes.</small><br>
      <button id="send">Enviar pedido</button>
      <h2>Resposta</h2><pre id="result">Ainda nao foi enviado nenhum pedido.</pre>
    </main>
    <script>
      const recurso = document.querySelector('#resource');
      const id = document.querySelector('#id');
      document.querySelector('#send').addEventListener('click', async () => {
        const metodo = document.querySelector('#method').value;
        const itemId = id.value.trim();
        if ((metodo === 'PUT' || metodo === 'DELETE') && !itemId) { alert('Indica o ID para atualizar ou apagar.'); return; }
        const url = '/api/' + recurso.value + ((metodo === 'GET' && itemId) || metodo === 'PUT' || metodo === 'DELETE' ? '/' + itemId : '');
        const utilizador = document.querySelector('#user').value;
        const palavraPasse = document.querySelector('#password').value;
        const opcoes = {method: metodo, headers: {'Authorization': 'Basic ' + btoa(utilizador + ':' + palavraPasse)}};
        if (metodo === 'POST' || metodo === 'PUT') {
          opcoes.headers['Content-Type'] = 'application/json';
          opcoes.body = document.querySelector('#body').value;
        }
        const resultado = document.querySelector('#result');
        try {
          const resposta = await fetch(url, opcoes);
          const texto = await resposta.text();
          resultado.textContent = 'HTTP ' + resposta.status + (texto ? '\\n' + texto : ' - sem conteudo');
        } catch (erro) { resultado.textContent = 'Nao foi possivel contactar a API: ' + erro; }
      });
    </script></body></html>
  HTML
end

# Confirma que o recurso existe antes de construir a consulta SQL.
def recurso(nome)
  RECURSOS[nome] || halt(404, { erro: 'Recurso nao encontrado' }.to_json)
end

# Le o JSON enviado pelo cliente e responde com erro se estiver mal formado.
def ler_json
  dados = JSON.parse(request.body.read)
  halt 400, { erro: 'O corpo tem de ser um objeto JSON' }.to_json unless dados.is_a?(Hash)
  dados
rescue JSON::ParserError
  halt 400, { erro: 'JSON invalido' }.to_json
end

# Converte uma linha da base de dados num objeto com os campos do recurso.
def mostrar(linha, campos)
  campos.each_with_object({ id: linha['id'] }) { |campo, objeto| objeto[campo] = linha[campo] }
end

# GET /api/pacientes lista todos os pacientes; o mesmo vale para os outros recursos.
get '/api/:recurso' do
  campos = recurso(params[:recurso])
  DB.execute("SELECT * FROM #{params[:recurso]}").map { |linha| mostrar(linha, campos) }.to_json
end

# POST cria um registo e devolve 201 Created com a sua localizacao.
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

# GET por ID devolve um registo ou 404 quando nao existe.
get '/api/:recurso/:id' do
  campos = recurso(params[:recurso])
  linha = DB.get_first_row("SELECT * FROM #{params[:recurso]} WHERE id = ?", params[:id])
  halt 404, { erro: 'ID nao encontrado' }.to_json unless linha
  mostrar(linha, campos).to_json
end

# PUT atualiza todos os campos permitidos de um registo existente.
put '/api/:recurso/:id' do
  nome = params[:recurso]
  campos = recurso(nome)
  dados = ler_json
  valores = campos.map { |campo| dados[campo] }
  conjuntos = campos.map { |campo| "#{campo} = ?" }.join(', ')
  DB.execute("UPDATE #{nome} SET #{conjuntos} WHERE id = ?", valores + [params[:id]])
  halt 404, { erro: 'ID nao encontrado' }.to_json if DB.changes.zero?
  mostrar(DB.get_first_row("SELECT * FROM #{nome} WHERE id = ?", params[:id]), campos).to_json
end

# DELETE remove um registo e devolve 204 No Content.
delete '/api/:recurso/:id' do
  recurso(params[:recurso])
  DB.execute("DELETE FROM #{params[:recurso]} WHERE id = ?", params[:id])
  halt 404, { erro: 'ID nao encontrado' }.to_json if DB.changes.zero?
  status 204
  body ''
end

# Trata referencias invalidas e registos relacionados que nao podem ser apagados.
error SQLite3::ConstraintException do
  status 400
  { erro: 'Dados invalidos ou recurso ainda relacionado' }.to_json
end

# Inicia o servidor local na porta 5000.
set :port, 5000
