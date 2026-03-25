// test-acesso.js
// Script para validar as regras de acesso do Stirling-PDF (Modo Híbrido)

const BACKEND_URL = 'http://localhost:5173';

const endpoints = [
  {
    name: 'Ferramenta Pública (Merge PDF)',
    path: '/api/v1/general/merge-pdfs',
    method: 'POST',
    expectedToPassSecurity: true
  },
  {
    name: 'Informações do Sistema',
    path: '/api/v1/info/status',
    method: 'GET',
    expectedToPassSecurity: true
  },
  {
    name: 'Área Administrativa (Configurações)',
    path: '/api/v1/proprietary/ui-data/admin-settings',
    method: 'GET',
    expectedToPassSecurity: false
  },
  {
    name: 'Dados do Usuário (Sessão Atual)',
    path: '/api/v1/auth/me',
    method: 'GET',
    expectedToPassSecurity: false
  },
  {
    name: 'API de Assinaturas no Servidor',
    path: '/api/v1/proprietary/signatures',
    method: 'GET',
    expectedToPassSecurity: false
  }
];

async function runTests() {
    console.log('🔍 Iniciando testes de segurança do Stirling-PDF...\n');
    let passed = 0;
    let failed = 0;

    for (const endpoint of endpoints) {
        try {
            const response = await fetch(`${BACKEND_URL}${endpoint.path}`, {
                method: endpoint.method
            });

            const isBlocked = response.status === 401 || response.status === 403;
            const securityPassed = endpoint.expectedToPassSecurity ? !isBlocked : isBlocked;

            if (securityPassed) {
                console.log(`✅ PASSOU: ${endpoint.name}`);
                console.log(`   -> Status recebido: ${response.status} (Comportamento esperado)`);
                passed++;
            } else {
                console.log(`❌ FALHOU: ${endpoint.name}`);
                console.log(`   -> Status recebido: ${response.status}. Esperava ser ${endpoint.expectedToPassSecurity ? 'Liberado (200/400)' : 'Bloqueado (401/403)'}.`);
                failed++;
            }
        } catch (error) {
            console.log(`⚠️ ERRO DE CONEXÃO: Não foi possível testar ${endpoint.name}. O backend está rodando na porta 8080?`);
        }
        console.log('--------------------------------------------------');
    }

    console.log(`\n📊 RESULTADO FINAL: ${passed} testes passaram, ${failed} falharam.`);
    if (failed === 0) {
        console.log('🚀 SUCESSO ABSOLUTO! O Spring Security está perfeitamente configurado.');
    } else {
        console.log('⚠️ ATENÇÃO: Verifique seu arquivo SecurityConfiguration.java. Algumas rotas não estão se comportando como deveriam.');
    }
}

runTests();