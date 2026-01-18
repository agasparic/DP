#!/usr/bin/env bash

cat <<'EOF'
 __    __   ______                                    __                     
|  \  |  \ /      \                                  |  \                    
| $$\ | $$|  $$$$$$\  ______   ______   __   __   __ | $$  ______    ______  
| $$$\| $$| $$   \$$ /      \ |      \ |  \ |  \ |  \| $$ /      \  /      \ 
| $$$$\ $$| $$      |  $$$$$$\ \$$$$$$\| $$ | $$ | $$| $$|  $$$$$$\|  $$$$$$\
| $$\$$ $$| $$   __ | $$   \$$/      $$| $$ | $$ | $$| $$| $$    $$| $$   \$$
| $$ \$$$$| $$__/  \| $$     |  $$$$$$$| $$_/ $$_/ $$| $$| $$$$$$$$| $$      
| $$  \$$$ \$$    $$| $$      \$$    $$ \$$   $$   $$| $$ \$$     \| $$      
 \$$   \$$  \$$$$$$  \$$       \$$$$$$$  \$$$$$\$$$$  \$$  \$$$$$$$ \$$      
                                                                             
                                                                             
                                                                                                                                        
EOF

AGENT_NAME="NCrawler"
TIMEOUT=5
CONF_FILE="ncrawler.conf"
OUTDIR="output"

mkdir -p "$OUTDIR"

log() {
    printf "[%s] %s\n" "$AGENT_NAME" "$1"
}

parse_list() { tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

normalize_path() {
    local path="$1"
    if [ "$path" = "/" ] || [ -z "$path" ]; then echo ""; else echo "$path" | tr '/' '_' | sed 's/^_//'; fi
}

artifact_name() {
    local host="$1"; local path="$2"; local norm
    norm=$(normalize_path "$path")
    if [ -z "$norm" ]; then echo "$host"; else echo "${host}_${norm}"; fi
}

fetch_http() {
    local host="$1"; local port="$2"; local path="$3"
    {
        printf "GET %s HTTP/1.1\r\n" "$path"
        printf "Host: %s\r\n" "$host"
        printf "User-Agent: %s/1.0\r\n" "$AGENT_NAME"
        printf "Connection: close\r\n"
        printf "\r\n"
    } | timeout "$TIMEOUT" nc "$host" "$port" 2>/dev/null
}

html_to_text() {
    local infile="$1"
    if grep -qi '<body' "$infile"; then
        sed -n '/<body\(\s\|>\)/I,/<\/body>/I p' "$infile" > "${infile}.body"
        in="${infile}.body"
    else
        in="$infile"
    fi
    sed -E 's/<script[^>]*>.*?<\/script>//Ig; s/<style[^>]*>.*?<\/style>//Ig' "$in" \
    | sed -E 's/<!--(.|\n)*?-->//g' \
    | sed -E 's/<[^>]+>/ /g' \
    | sed -E 's/&nbsp;/ /Ig; s/&lt;/</Ig; s/&gt;/>/Ig; s/&amp;/&/Ig; s/&quot;/"/Ig; s/&#39;/'"'"'/Ig' \
    | tr '\r\n' ' ' \
    | sed -E 's/[[:space:]]+/ /g' \
    | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' \
    > "${infile}.txt.tmp"
    mv "${infile}.txt.tmp" "${infile}.txt"
    [ -f "${infile}.body" ] && rm -f "${infile}.body"
    echo "${infile}.txt"
}

split_sentences() { sed -E 's/([.?!]) +/\1\n/g'; }

TARGETS=$(grep -i '^TARGETS:' "$CONF_FILE" | cut -d':' -f2- | parse_list)
PATHS=$(grep -i '^PATHS:' "$CONF_FILE" | cut -d':' -f2- | parse_list)

SEARCH_TERM=""
SILENT_MODE=0
if [ $# -ge 1 ]; then
    SEARCH_TERM="$1"
    SILENT_MODE=1
fi

success_count=0
error_count=0
total_found=0

for target in $TARGETS; do
    host="${target%%:*}"
    port="${target##*:}"
    [ "$host" = "$port" ] && port=80

    for path in $PATHS; do
        tmpfile=$(mktemp)
        base=$(artifact_name "$host" "$path")

        if [ "$SILENT_MODE" -eq 0 ]; then
            log "Fetching http://$host:$port$path"
        fi

        fetch_http "$host" "$port" "$path" > "$tmpfile"

        status_line=$(head -n 1 "$tmpfile" 2>/dev/null || true)
        status_code=$(echo "$status_line" | awk '{print $2}')

        if [[ ! "$status_code" =~ ^[0-9]{3}$ ]]; then
            rm -f "$tmpfile"
            ((error_count++))
            continue
        fi

        if [ "$status_code" != "200" ]; then
            if [ "$SILENT_MODE" -eq 0 ]; then
                report="$OUTDIR/${base}_Error${status_code}.report"
                {
                    echo "Agent: $AGENT_NAME"
                    echo "Target: http://$host:$port$path"
                    echo "Status: $status_line"
                    echo
                    sed -n '1,/^\r$/p' "$tmpfile"
                } > "$report"
                log "Saved error report: $(basename "$report")"
            fi
            rm -f "$tmpfile"
            ((error_count++))
            continue
        fi

        bodyfile=$(mktemp)
        mv "$tmpfile" "$bodyfile"

        textfile=$(html_to_text "$bodyfile")

        if [ "$SILENT_MODE" -eq 0 ]; then
            final_txt="$OUTDIR/${base}.txt"
            mv "$textfile" "$final_txt"
            rm -f "$bodyfile"
            log "Saved text: $(basename "$final_txt")"
            report="$OUTDIR/${base}.report"
            
            {
                echo "Agent: $AGENT_NAME"
                echo "Target: http://$host:$port$path"
                echo "Status: $status_line"
                echo
                sed -n '1,/^\r$/p' "$bodyfile" 2>/dev/null || true
                echo
                echo "---- Title ----"
                grep -i -o '<title[^>]*>.*</title>' "$final_txt" 2>/dev/null | sed 's/<[^>]*>//g' || true
            } > "$report"
            
            log "Saved report: $(basename "$report")"
            ((success_count++))
        
        else
            sentences_file=$(mktemp)
            cat "$textfile" | split_sentences > "$sentences_file"
            term_regex=$(printf '%s' "$SEARCH_TERM" | sed 's/[]\/$*.^|[]/\\&/g')
            matches=()
            
            while IFS= read -r line; do
                if echo "$line" | grep -qi -- "$SEARCH_TERM"; then
                    highlighted=$(echo "$line" | sed -E "s/($term_regex)/\x1b[1m\1\x1b[0m/Ig")
                    matches+=("$highlighted")
                fi
            done < "$sentences_file"
            
            rm -f "$sentences_file" "$textfile" "$bodyfile"
            n=${#matches[@]}
            total_found=$((total_found + n))
            
            if [ "$n" -gt 0 ]; then
                printf "[%s]: Found (%d) sentences:\n" "$AGENT_NAME" "$n"
                for m in "${matches[@]}"; do printf "%s\n" "$m"; done
            else
                printf "[%s]: Found (0) sentences.\n" "$AGENT_NAME"
            fi
            ((success_count++))
          fi
done
done

if [ "$SILENT_MODE" -eq 0 ]; then
    if [ "$error_count" -eq 0 ]; then
        log "Site(s) fetched successfully. Reports are in: $OUTDIR/"
    else
        log "Crawl completed with $success_count successful fetch(es) and $error_count error(s). See reports in: $OUTDIR/"
    fi
else
    log "Total sentences found with crawl: $total_found"
fi

