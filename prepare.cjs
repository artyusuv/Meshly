// Node.js 18+, Git. Only build into a fresh directory.
const fs = require('node:fs')
const {execFileSync} = require('node:child_process')
process.chdir(__dirname)
const base = '0c077b50f7499c13ad9745248d9a6441eb023fa8'
const origin = 'https://github.com/ametistik1337/mesh_expressive-KMP.git'
const git = (...args) => execFileSync('git', args, {stdio:'inherit'})
fs.mkdirSync('source')
git('init','-q','source')
git('-C','source','-c','core.autocrlf=false','fetch','--depth=1', origin, base)
git('-C','source','-c','core.autocrlf=false','checkout','--detach',base)
for (const [file, edits] of Object.entries(require('./edits.json'))) {
  const name = 'source/' + file
  const lines = fs.readFileSync(name,'utf8').replaceAll('\r\n','\n').split('\n')
  for (const edit of edits.slice().reverse()) {
    lines.splice(edit.at - 1, edit.remove, ...edit.insert)
  }
  fs.writeFileSync(name,lines.join('\n'))
}
fs.cpSync('overlay','source',{recursive:true})
fs.chmodSync('source/gradlew',0o755)
console.log('Meshly 1.1 (48) ready in source/')
