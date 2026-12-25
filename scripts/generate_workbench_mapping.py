# ==============================================================================
# 【脚本作用】
# 本脚本为 UCLC 项目的静态多语言字典批量生成器。脱离 CATIA 运行时，通过直接扫描
# CATIA 安装目录下的 resources\msgcatalog 资源库，逆向解析 .CATRsc 与 .CATNls 文件，
# 提取 Workbench / Workshop 的底层内部 ID (Access 属性) 及其在 8 种主要语言下的
# UI 显示名称 (Title 属性)，最终生成全语种映射字典保存至 data\workbench_mapping.json。
#
# 【使用方法】
# 1. 直接运行脚本：python generate_workbench_mapping.py
# 2. 脚本会自动侦测当前系统中 CATIA 的 msgcatalog 物理目录；若未侦测到或需指定特定版本，
#    可根据提示手动输入 msgcatalog 的绝对路径。
# 3. 脚本自动处理各语言包的特殊字符编码 (如 Shift-JIS / GBK / CP1252 等)，并在 UCLC 
#    根目录下的 data 文件夹中生成完整映射字典。
# ==============================================================================

import os
import glob
import re
import json
import argparse

def is_chinese_system():
    try:
        import ctypes
        lang_id = ctypes.windll.kernel32.GetUserDefaultUILanguage()
        return (lang_id & 0x3FF) == 0x04
    except Exception:
        return False

def T(zh_str, en_str):
    return zh_str if is_chinese_system() else en_str

def detect_catia_path():
    default_paths = glob.glob(r"C:\Program Files\Dassault Systemes\B*\win_b64\resources\msgcatalog")
    if default_paths and os.path.exists(default_paths[0]):
        return default_paths[0]
    
    try:
        import subprocess
        output = subprocess.check_output('wmic process where "name=\'CNEXT.exe\'" get ExecutablePath', shell=True).decode(errors='ignore')
        paths = [p.strip() for p in output.split('\n') if 'CNEXT.exe' in p]
        if paths:
            bin_dir = os.path.dirname(paths[0])
            win_b64_dir = os.path.dirname(os.path.dirname(bin_dir))
            msg_dir = os.path.join(win_b64_dir, 'resources', 'msgcatalog')
            if os.path.exists(msg_dir):
                return msg_dir
    except Exception:
        pass
        
    return None

def generate_mapping(msgcatalog_path, existing_mapping=None):
    existing_mapping = existing_mapping or {}
    languages = [
        'English', 'French', 'German', 'Italian', 
        'Japanese', 'Korean', 'Russian', 'Simplified_Chinese'
    ]
    
    access_pattern = re.compile(r'^\s*([A-Za-z0-9_]+)\.Access\s*=\s*"([^"]+)";', re.IGNORECASE)
    id_to_prefix = {}
    raw_rsc_pairs = []
    
    print(T("\n[*] 正在解析根目录的 .CATRsc 资源文件...", "\n[*] Parsing .CATRsc resource files in the root directory..."))
    rsc_files = glob.glob(os.path.join(msgcatalog_path, "*.CATRsc"))
    for filepath in rsc_files:
        try:
            with open(filepath, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    match = access_pattern.search(line)
                    if match:
                        prefix, access = match.group(1), match.group(2)
                        id_to_prefix[access] = prefix
                        raw_rsc_pairs.append((prefix, access))
        except Exception:
            pass

    nls_files = glob.glob(os.path.join(msgcatalog_path, "*.CATNls"))
    for filepath in nls_files:
        basename = os.path.basename(filepath)[:-7]
        if "Wkb" in basename or "Wks" in basename or "Workshop" in basename or "Workbench" in basename:
            if basename not in id_to_prefix:
                id_to_prefix[basename] = basename

    print(T(f"[*] 提取到 {len(id_to_prefix)} 个内部映射，开始抓取多语言名称...", f"[*] Extracted {len(id_to_prefix)} internal mappings, fetching multi-language names..."))

    title_pattern = re.compile(r'^\s*([A-Za-z0-9_]+)\.Title\s*=\s*"([^"]+)";', re.IGNORECASE)
    
    def extract_title(nls_filepath, expected_prefix, lang):
        if not os.path.exists(nls_filepath):
            return None
            
        enc_map = {
            'Japanese': ['shift_jis', 'utf-8'],
            'Korean': ['euc_kr', 'utf-8'],
            'Russian': ['windows-1251', 'utf-8'],
            'Simplified_Chinese': ['gbk', 'utf-8'],
            'French': ['windows-1252', 'utf-8'],
            'German': ['windows-1252', 'utf-8'],
            'Italian': ['windows-1252', 'utf-8'],
            'English': ['windows-1252', 'utf-8']
        }
        
        for enc in enc_map.get(lang, ['utf-8', 'latin1']):
            try:
                with open(nls_filepath, "r", encoding=enc) as f:
                    content = f.read()
                for line in content.splitlines():
                    match = title_pattern.search(line)
                    if match and match.group(1).lower() == expected_prefix.lower():
                        return match.group(2)
            except Exception:
                pass
        return None

    all_rsc_access = {access for _, access in raw_rsc_pairs}
    rsc_prefix_to_access = {p: a for p, a in raw_rsc_pairs if p != a}

    mapping_result = {k: dict(v) for k, v in existing_mapping.items() if isinstance(v, dict)}
    
    for internal_id, prefix in id_to_prefix.items():
        # 跳过仅作为其他 internal_id 别名的冗余 prefix（除非既有映射已收录），避免污染 GetWbIdByUI 字典序
        if internal_id not in mapping_result and internal_id in rsc_prefix_to_access and rsc_prefix_to_access[internal_id] != internal_id:
            if internal_id not in all_rsc_access:
                continue
        translations = {}
        for lang in languages:
            if lang == 'English':
                nls_path = os.path.join(msgcatalog_path, f"{prefix}.CATNls")
            else:
                nls_path = os.path.join(msgcatalog_path, lang, f"{prefix}.CATNls")
                
            title = extract_title(nls_path, prefix, lang)
            if title:
                translations[lang] = title
                
        if translations:
            if internal_id in mapping_result:
                # 仅补充既有条目缺失的语种，避免覆盖人工补录的翻译
                for lang, title in translations.items():
                    mapping_result[internal_id].setdefault(lang, title)
            else:
                mapping_result[internal_id] = translations

    com_id_map = {}
    seen_prefix_low = {}
    for prefix, access in raw_rsc_pairs:
        if access not in mapping_result or prefix == access:
            continue
        p_low = prefix.lower()
        if p_low in seen_prefix_low:
            prev_prefix, prev_access = seen_prefix_low[p_low]
            if prev_access != access:
                print(T(
                    f"[!] 警告: COM ID 冲突 ({prefix} -> {access}，已保留 {prev_prefix} -> {prev_access})",
                    f"[!] Warning: COM ID conflict ({prefix} -> {access}, keeping {prev_prefix} -> {prev_access})"
                ))
            continue
        seen_prefix_low[p_low] = (prefix, access)
        com_id_map[prefix] = access

    return mapping_result, dict(sorted(com_id_map.items()))

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=T("CATIA 工作台多语言映射提取工具", "CATIA Workbench Multi-Language Mapping Tool"))
    parser.add_argument("--msgcatalog", dest="msgcatalog", default="", help=T("CATIA msgcatalog 绝对路径（传入后跳过交互）", "Absolute path to CATIA msgcatalog directory (non-interactive)"))
    args = parser.parse_args()

    print("=" * 60)
    print(T(" CATIA 工作台多语言映射提取工具 (UCLC)", " CATIA Workbench Multi-Language Mapping Tool (UCLC)"))
    print("=" * 60)
    
    if args.msgcatalog:
        msg_path = args.msgcatalog.strip()
        print(T(f"\n[+] 使用指定 msgcatalog 目录:\n    {msg_path}", f"\n[+] Using specified msgcatalog directory:\n    {msg_path}"))
    else:
        auto_path = detect_catia_path()
        
        if auto_path:
            print(T(f"\n[+] 自动侦测到 CATIA msgcatalog 目录:\n    {auto_path}", f"\n[+] Auto-detected CATIA msgcatalog directory:\n    {auto_path}"))
            prompt = T("\n确认使用此路径？(按回车确认，或直接输入新的路径): ", "\nConfirm to use this path? (Press Enter to confirm, or input a new path): ")
            user_input = input(prompt).strip()
            msg_path = user_input if user_input else auto_path
        else:
            print(T("\n[-] 未能自动侦测到 CATIA 目录。", "\n[-] Failed to auto-detect CATIA directory."))
            prompt = T("请输入你的 msgcatalog 绝对路径: ", "Please input your msgcatalog absolute path: ")
            msg_path = input(prompt).strip()

    if not os.path.exists(msg_path):
        print(T(f"\n[!] 错误: 路径不存在或无效 -> {msg_path}", f"\n[!] Error: Path does not exist or is invalid -> {msg_path}"))
        exit(1)
        
    script_dir = os.path.dirname(os.path.abspath(__file__))
    
    # 尝试寻找 UCLC 根目录 (特征：包含 UCLC.ahk)
    def find_uclc_root(start_path):
        current = start_path
        for _ in range(3):  # 最多往上找3层
            if os.path.exists(os.path.join(current, "UCLC.ahk")):
                return current
            parent = os.path.dirname(current)
            if parent == current:
                break
            current = parent
        return None

    uclc_root = find_uclc_root(script_dir)
    
    if uclc_root:
        # 如果在 UCLC 项目内运行，规范输出到 data 文件夹
        target_dir = os.path.join(uclc_root, "data")
    else:
        # 如果被单独拎出去运行（绿色版模式），直接存在同级目录
        target_dir = script_dir
        
    if not os.path.exists(target_dir):
        os.makedirs(target_dir)
        
    out_file = os.path.join(target_dir, "workbench_mapping.json")
    existing_mapping = {}
    if os.path.exists(out_file):
        try:
            with open(out_file, "r", encoding="utf-8") as f:
                existing_data = json.load(f)
            existing_mapping = existing_data.get("mapping", existing_data) if isinstance(existing_data, dict) else {}
        except Exception:
            existing_mapping = {}

    mapping, com_id_map = generate_mapping(msg_path, existing_mapping=existing_mapping)
    version = "Unknown"
    match = re.search(r"\\(B\d+)\\", msg_path, re.IGNORECASE)
    if match:
        version = match.group(1).upper()
        
    out_data = {
        "_version": version,
        "mapping": mapping,
        "com_id_map": com_id_map
    }
    
    with open(out_file, "w", encoding="utf-8") as f:
        json.dump(out_data, f, ensure_ascii=False, indent=4)
        
    print(T(f"\n[+] 成功生成了 {len(mapping)} 个工作台的全语种映射字典及 {len(com_id_map)} 条 COM ID 映射。", f"\n[+] Successfully generated multi-language mapping dictionary for {len(mapping)} workbenches and {len(com_id_map)} COM ID mappings."))
    print(T(f"[+] 字典已保存至:\n    {out_file}", f"[+] Dictionary saved to:\n    {out_file}"))

