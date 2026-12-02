<?php
/**
 * 管理员退出
 */
require_once __DIR__ . '/../config.php';

if (session_status() === PHP_SESSION_NONE) {
    session_start();
}

if (!empty($_SESSION['admin_id'])) {
    write_op_log($_SESSION['admin_id'], 'logout', $_SESSION['admin_username'] ?? '', '管理员退出');
}

session_destroy();
header('Location: login.php');
exit;
