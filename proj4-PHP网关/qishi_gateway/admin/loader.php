<?php
/**
 * 插件模版管理已合并入「在线更新」页 (updates.php)
 * 三种产物(封挂网关exe / M2插件dll / GameLoader模板)统一发布管理。
 * 本文件保留仅作旧书签跳转。
 */
require_once dirname(__DIR__) . '/config.php';
check_admin_login();
header('Location: updates.php');
exit;
