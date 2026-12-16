#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$page = Join-Path $repo 'layout\Library\Application Support\EeveeSpotify.bundle\SpicyLyricsRenderer\index.html'
$session = "spicy-attribution-$PID"
try {
    & agent-browser --session $session open ([Uri]$page).AbsoluteUri
    Get-Content (Join-Path $PSScriptRoot 'browser-fixture.js') -Raw | & agent-browser --session $session eval --stdin | Out-Null
    foreach ($surface in @('fullscreen', 'card', 'inline')) {
        if ($surface -eq 'fullscreen') { & agent-browser --session $session set viewport 393 852 | Out-Null }
        elseif ($surface -eq 'card') { & agent-browser --session $session set viewport 360 320 | Out-Null }
        else { & agent-browser --session $session set viewport 340 52 | Out-Null }
        "SpicyQA.send('bootstrap',{surface:'$surface',preferences:{fontSize:100}})" | & agent-browser --session $session eval --stdin | Out-Null
        $raw = @'
(async()=>{
  const session=SpicyQA.observe({positionMs:1000,durationMs:10000,isPlaying:false,isPaused:true,isAdvancing:false});
  SpicyQA.send('lyrics',{state:'ready',trackId:session.trackId,generation:session.generation,data:{
    Type:'Line',source:'spicy_lyrics',Content:[{Type:'Vocal',Text:'Credit fixture',StartTime:0,EndTime:10}],
    UploadAttribution:{Uploader:{username:'Uploader fixture',url:'https://spicylyrics.org/u/uploader'},Maker:{username:'Maker fixture',url:'https://spicylyrics.org/u/maker'}}
  }});
  await new Promise(requestAnimationFrame); await new Promise(requestAnimationFrame);
  const scroller=document.querySelector('#lyrics-scroller'),credit=document.querySelector('.lyrics-credit');
  scroller.style.scrollBehavior='auto';scroller.scrollTop=scroller.scrollHeight;
  await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame);
  const links=[...credit.querySelectorAll('a')],bounds=scroller.getBoundingClientRect(),r=links[1].getBoundingClientRect();
  SpicyQA.clearMessages();links[1].click();
  const messages=SpicyQA.messages.filter(m=>m.type==='openCredit'||m.type==='openFullscreen');
  const pass=credit.textContent.includes('Spicy Lyrics')&&links.length===2&&r.top<bounds.bottom&&r.bottom>bounds.top
    &&messages.length===1&&messages[0].type==='openCredit'&&messages[0].url==='https://spicylyrics.org/u/maker';
  return JSON.stringify({pass,credit:credit.textContent,visibleLink:{top:r.top,bottom:r.bottom},viewport:{top:bounds.top,bottom:bounds.bottom},messages});
})()
'@ | & agent-browser --session $session eval --stdin
        if ($LASTEXITCODE -ne 0) { throw "Attribution browser evaluation failed" }
        $result = ($raw | ConvertFrom-Json) | ConvertFrom-Json
        if (!$result.pass) { throw "$surface attribution failed: $raw" }
        Write-Host "PASS $surface attribution remains reachable with working contributor links"
    }
} finally { & agent-browser --session $session close | Out-Null }
