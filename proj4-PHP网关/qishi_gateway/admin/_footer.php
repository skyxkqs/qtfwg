<?php
/**
 * 管理后台公共尾部
 */
?>
<footer class="site-footer">
    <div class="footer-links">
        <a href="index.php">管理首页</a>
        <a href="adverts.php">公告/广告管理</a>
        <a href="stats.php">使用统计</a>
        <a href="logs.php">操作审计</a>
        <a href="../api.php?action=version" target="_blank" rel="noopener">API 版本</a>
    </div>
    <div class="copy">&copy; <?php echo date('Y'); ?> 其实版本授权系统 · 擎天反挂 专业传奇M2封挂网关 · All Rights Reserved.</div>
</footer>

</div>
</div>
<script>
// CSRF防护: 给页面所有POST表单自动注入token字段(服务端_header.php统一校验)
(function(){
  var token='<?php echo csrf_token(); ?>';
  document.querySelectorAll('form').forEach(function(f){
    if((f.method||'get').toLowerCase()!=='post')return;
    if(f.querySelector('input[name="csrf_token"]'))return;
    var input=document.createElement('input');
    input.type='hidden';input.name='csrf_token';input.value=token;
    f.appendChild(input);
  });
})();
// 自动给表格加横向滚动包裹
document.querySelectorAll('table').forEach(function(t){
  if(!t.parentElement.classList.contains('table-wrap') && !t.parentElement.classList.contains('data-table')){
    var wrap=document.createElement('div');
    wrap.className='table-wrap';
    t.parentNode.insertBefore(wrap,t);
    wrap.appendChild(t);
  }
});
// 点击导航链接后关闭汉堡菜单
document.querySelectorAll('.topbar nav a').forEach(function(a){
  a.addEventListener('click',function(){
    document.getElementById('mainNav').classList.remove('show');
  });
});
// 点击页面其他区域关闭汉堡菜单
document.addEventListener('click',function(e){
  var nav=document.getElementById('mainNav');
  var toggle=document.querySelector('.menu-toggle');
  if(nav&&nav.classList.contains('show')&&!nav.contains(e.target)&&!toggle.contains(e.target)){
    nav.classList.remove('show');
  }
});
</script>
</body>
</html>
