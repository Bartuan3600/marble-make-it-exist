const $=id=>document.getElementById(id), invoices=[['INV-204','Alder Studio','1,840.00'],['INV-205','Fern Press','620.00'],['INV-206','Ochre Paper','2,315.50'],['INV-207','Studio Eight','948.00']];
let count=0, busy=false;
function render(){
 $('rows').innerHTML=invoices.map((row,i)=>'<tr class="'+(i>count?'empty':i?'added':'')+'">'+row.map((v,j)=>'<td>'+(i>count?'&nbsp;':(j===2?'€':'')+v)+'</td>').join('')+'</tr>').join('');
 $('skip').disabled=busy||count>0;
 $('action').textContent=busy?'Stop':count?'Undo':'Fill rows';
 $('speech').textContent=busy?'Checking row '+(count+1)+'…':count?count+' verified'+(count<3?' · '+(3-count)+' left':''):'Finish these '+($('skip').checked?2:3)+'?';
}
$('skip').onchange=render;
let timer;
$('action').onclick=()=>{
 if(busy){clearInterval(timer);busy=false;render();return}
 if(count){count=0;render();return}
 busy=true;render();timer=setInterval(()=>{count++;if(count===($('skip').checked?2:3)){clearInterval(timer);busy=false}render()},520)
};render();
