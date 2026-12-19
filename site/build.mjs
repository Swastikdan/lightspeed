import { mkdir, copyFile, writeFile, readFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
process.chdir(fileURLToPath(new URL('.', import.meta.url)))
await mkdir('dist/screenshots', {recursive:true})
for (const file of ['icon.svg','icon-dark.svg','mark.svg','mark-dark.svg','style.css']) await copyFile(file,'dist/'+file)
for (const shot of ['macos-home.png','android-home.png','android-access-gate.png']) {
  await copyFile('../docs/screenshots/'+shot, 'dist/screenshots/'+shot)
}

// Generate a fixed landscape so the illustration stays identical across builds.
let seed = 275
function random() {
  seed = (Math.imul(seed,1664525)+1013904223)>>>0
  return seed / 2**32
}
function ridge(heights, color, trees=0) {
  let path = 'M0 600'
  for(let x=0;x<1800;x+=2){
    const position=x*(heights.length-1)/1800
    const i=Math.floor(position)
    const y=Math.round(heights[i]+(heights[i+1]-heights[i])*(position-i)
      + 5*Math.sin(x/16+heights[0])+3*Math.cos(x/6)+random()*4)
    path+='L'+x+' '+y
    if(trees && random()<0.52){
      const h=Math.round(trees*(0.18+random()**3))
      path+='l2 -'+h+' 3 '+h
    }
  }
  return '<path fill="'+color+'" d="'+path+'L1800 600Z"/>'
}
await writeFile('dist/range.svg',`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1800 600" preserveAspectRatio="none">
${ridge([131,165,106,156,176,120,187,213,240,207,194,162,123,176,141,82,146,102,130],'#cbe7ff')}
${ridge([180,205,172,234,207,269,225,266,284,280,259,226,259,207,239,168,202,150,180],'#a7d5fc')}
${ridge([192,254,267,297,351,369,310,282,332,284,261,210,232],'#77b6ef',9)}
${ridge([303,314,378,428,473,408,352,321,272],'#448fd9',18)}
${ridge([364,424,495,525,540,514,459,410,376],'#2268b5',36)}
${ridge([477,508,574,600,620,600,588,498,455],'#114987',62)}
</svg>`)

const folders = names => names.map(name=>[name,'','folder'])
function rows(files) {
  return files.map(([name,size,type])=>
    `<div class="row ${type==='movie'?'selected':''}"><i class="${type}"></i>${name}<small>${size}</small></div>`
  ).join('')
}
const html=(await readFile('index.html','utf8'))
  .replace('<!--mac-->',rows([...folders(['Design','Field recordings','Travel photos']),['Coast.jpg','4.3 MB','photo'],['Itinerary.pdf','824 KB','pdf'],['Notes.txt','12 KB','txt']]))
  .replace('<!--phone-->',rows([...folders(['Camera','Screenshots']),['Alpine trail.mp4','1.2 GB','movie'],['Blue hour.jpg','6.2 MB','photo'],['Lake view.jpg','3.8 MB','photo'],['Sunrise.jpg','5.1 MB','photo']]))
await writeFile('dist/index.html',html)
