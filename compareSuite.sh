#!/bin/bash
# compareSuite.sh - Parallel test suite comparator with valgrind leak detection
# Usage: ./compareSuite.sh suite-file program1 program2 [options]
#
# Options:
#   --parallel N    Run up to N tests in parallel (default: 1, use 0 for unlimited)
#   --timeout N     Kill tests exceeding N seconds (default: 0, no timeout)
#   --skip-valgrind Skip memory leak checking for faster runs
#   --diff-only     Show unified diff for failures instead of full output
#   --json          Output results in JSON format
#   --log FILE      Write detailed log to FILE
#   --help          Show this help message

set -o pipefail

# ============================================================================
# CONFIGURATION & DEFAULTS
# ============================================================================

PARALLEL_JOBS=1
TIMEOUT_SECS=0
SKIP_VALGRIND=false
DIFF_ONLY=false
JSON_OUTPUT=false
LOG_FILE=""
VERBOSE=false

# Colors
RED='\e[31m'
GREEN='\e[32m'
YELLOW='\e[33m'
BLUE='\e[34m'
NC='\e[0m' # No Color

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

show_help() {
    head -20 "$0" | tail -15
    exit 0
}

log_msg() {
    local level="$1"
    shift
    local msg="$*"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$timestamp] [$level] $msg" >> "$LOG_FILE" 2>/dev/null
    if $VERBOSE; then
        echo "[$level] $msg"
    fi
}

error_exit() {
    echo -e "${RED}ERROR: $1${NC}" >&2
    log_msg "ERROR" "$1"
    cleanup
    exit 1
}

warning() {
    echo -e "${YELLOW}WARNING: $1${NC}" >&2
    log_msg "WARN" "$1"
}

info() {
    echo -e "${BLUE}$1${NC}"
    log_msg "INFO" "$1"
}

# ============================================================================
# CLEANUP & SIGNAL HANDLING
# ============================================================================

declare -a TEMP_FILES=()
declare -a BACKGROUND_PIDS=()

cleanup() {
    # Remove all temp files
    for f in "${TEMP_FILES[@]}"; do
        rm -f "$f" 2>/dev/null
    done
    
    # Kill any remaining background jobs
    for pid in "${BACKGROUND_PIDS[@]}"; do
        kill "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
    done
}

trap cleanup EXIT INT TERM

register_temp() {
    TEMP_FILES+=("$1")
}

# ============================================================================
# ARGUMENT PARSING
# ============================================================================

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --parallel)
                PARALLEL_JOBS="$2"
                shift 2
                ;;
            --timeout)
                TIMEOUT_SECS="$2"
                shift 2
                ;;
            --skip-valgrind)
                SKIP_VALGRIND=true
                shift
                ;;
            --diff-only)
                DIFF_ONLY=true
                shift
                ;;
            --json)
                JSON_OUTPUT=true
                shift
                ;;
            --log)
                LOG_FILE="$2"
                shift 2
                ;;
            --verbose)
                VERBOSE=true
                shift
                ;;
            --help|-h)
                show_help
                ;;
            -*)
                error_exit "Unknown option: $1"
                ;;
            *)
                POSITIONAL+=("$1")
                shift
                ;;
        esac
    done
}

# ============================================================================
# VALIDATION
# ============================================================================

validate_environment() {
    # Check required arguments
    if [[ ${#POSITIONAL[@]} -ne 3 ]]; then
        error_exit "Usage: $0 suite-file program1 program2 [options]"
    fi
    
    local suite_file="${POSITIONAL[0]}"
    local program1="${POSITIONAL[1]}"
    local program2="${POSITIONAL[2]}"
    
    # Check suite file exists
    [[ -f "$suite_file" ]] || error_exit "Suite file not found: $suite_file"
    [[ -r "$suite_file" ]] || error_exit "Cannot read suite file: $suite_file"
    
    # Check programs exist and are executable
    [[ -x "$program1" ]] || error_exit "Program 1 not found or not executable: $program1"
    [[ -x "$program2" ]] || error_exit "Program 2 not found or not executable: $program2"
    
    # Check valgrind if not skipping
    if ! $SKIP_VALGRIND; then
        command -v valgrind &>/dev/null || error_exit "valgrind is not installed (use --skip-valgrind to bypass)"
    fi
    
    # Validate parallel jobs
    if [[ "$PARALLEL_JOBS" -lt 0 ]]; then
        error_exit "Parallel jobs must be >= 0"
    fi
}

# ============================================================================
# TEST EXECUTION
# ============================================================================

run_single_test() {
    local stem="$1"
    local program1="$2"
    local program2="$3"
    local test_num="$4"
    local total_tests="$5"
    
    local tmp1=$(mktemp) && register_temp "$tmp1"
    local tmp2=$(mktemp) && register_temp "$tmp2"
    local val1=$(mktemp) && register_temp "$val1"
    local val2=$(mktemp) && register_temp "$val2"
    
    local args=""
    [[ -r "${stem}.args" ]] && args=$(cat "${stem}.args")
    
    local status1=0
    local status2=0
    
    # Build command with proper quoting
    local cmd1="$program1"
    local cmd2="$program2"
    
    # Run with or without input file
    if [[ -r "${stem}.in" ]]; then
        if $SKIP_VALGRIND; then
            if [[ $TIMEOUT_SECS -gt 0 ]]; then
                timeout "$TIMEOUT_SECS" $cmd1 $args < "${stem}.in" > "$tmp1" 2>/dev/null
                status1=$?
                timeout "$TIMEOUT_SECS" $cmd2 $args < "${stem}.in" > "$tmp2" 2>/dev/null
                status2=$?
            else
                $cmd1 $args < "${stem}.in" > "$tmp1" 2>/dev/null
                status1=$?
                $cmd2 $args < "${stem}.in" > "$tmp2" 2>/dev/null
                status2=$?
            fi
        else
            if [[ $TIMEOUT_SECS -gt 0 ]]; then
                timeout "$TIMEOUT_SECS" valgrind --leak-check=full --error-exitcode=100 --log-file="$val1" $cmd1 $args < "${stem}.in" > "$tmp1" 2>/dev/null
                status1=$?
                timeout "$TIMEOUT_SECS" valgrind --leak-check=full --error-exitcode=100 --log-file="$val2" $cmd2 $args < "${stem}.in" > "$tmp2" 2>/dev/null
                status2=$?
            else
                valgrind --leak-check=full --error-exitcode=100 --log-file="$val1" $cmd1 $args < "${stem}.in" > "$tmp1" 2>/dev/null
                status1=$?
                valgrind --leak-check=full --error-exitcode=100 --log-file="$val2" $cmd2 $args < "${stem}.in" > "$tmp2" 2>/dev/null
                status2=$?
            fi
        fi
    else
        if $SKIP_VALGRIND; then
            if [[ $TIMEOUT_SECS -gt 0 ]]; then
                timeout "$TIMEOUT_SECS" $cmd1 $args > "$tmp1" 2>/dev/null
                status1=$?
                timeout "$TIMEOUT_SECS" $cmd2 $args > "$tmp2" 2>/dev/null
                status2=$?
            else
                $cmd1 $args > "$tmp1" 2>/dev/null
                status1=$?
                $cmd2 $args > "$tmp2" 2>/dev/null
                status2=$?
            fi
        else
            if [[ $TIMEOUT_SECS -gt 0 ]]; then
                timeout "$TIMEOUT_SECS" valgrind --leak-check=full --error-exitcode=100 --log-file="$val1" $cmd1 $args > "$tmp1" 2>/dev/null
                status1=$?
                timeout "$TIMEOUT_SECS" valgrind --leak-check=full --error-exitcode=100 --log-file="$val2" $cmd2 $args > "$tmp2" 2>/dev/null
                status2=$?
            else
                valgrind --leak-check=full --error-exitcode=100 --log-file="$val1" $cmd1 $args > "$tmp1" 2>/dev/null
                status1=$?
                valgrind --leak-check=full --error-exitcode=100 --log-file="$val2" $cmd2 $args > "$tmp2" 2>/dev/null
                status2=$?
            fi
        fi
    fi
    
    # Check for timeout (exit code 124)
    local timeout1=false
    local timeout2=false
    [[ $status1 -eq 124 ]] && timeout1=true
    [[ $status2 -eq 124 ]] && timeout2=true
    
    # Compare outputs
    local passed=false
    local diff_output=""
    if diff -q "$tmp1" "$tmp2" > /dev/null 2>&1; then
        passed=true
    else
        diff_output=$(diff -u "$tmp1" "$tmp2" 2>/dev/null)
    fi
    
    # Check for memory leaks
    local leak_p1=false
    local leak_p2=false
    local leak_details_p1=""
    local leak_details_p2=""
    
    if ! $SKIP_VALGRIND; then
        if grep -q "definitely lost: [1-9]" "$val1" 2>/dev/null; then
            leak_p1=true
            leak_details_p1=$(grep "definitely lost:" "$val1" | head -1)
        fi
        if grep -q "definitely lost: [1-9]" "$val2" 2>/dev/null; then
            leak_p2=true
            leak_details_p2=$(grep "definitely lost:" "$val2" | head -1)
        fi
    fi
    
    # Output result (JSON or human-readable)
    if $JSON_OUTPUT; then
        local status="passed"
        $passed || status="failed"
        cat <<EOF
{
  "test": "$stem",
  "number": $test_num,
  "total": $total_tests,
  "status": "$status",
  "timeout_p1": $timeout1,
  "timeout_p2": $timeout2,
  "leak_p1": $leak_p1,
  "leak_p2": $leak_p2
}
EOF
    else
        if $passed; then
            echo -e "${GREEN}✓ PASS${NC} [$test_num/$total_tests] $stem"
            if $leak_p1; then
                echo -e "  ${YELLOW}⚠️  Memory leak in program1: $leak_details_p1${NC}"
            fi
            if $leak_p2; then
                echo -e "  ${YELLOW}⚠️  Memory leak in program2: $leak_details_p2${NC}"
            fi
        else
            echo -e "${RED}✗ FAIL${NC} [$test_num/$total_tests] $stem"
            if $timeout1 || $timeout2; then
                $timeout1 && echo "  Program 1 timed out"
                $timeout2 && echo "  Program 2 timed out"
            fi
            if $DIFF_ONLY && [[ -n "$diff_output" ]]; then
                echo "  Diff:"
                echo "$diff_output" | head -20 | sed 's/^/    /'
                [[ $(echo "$diff_output" | wc -l) -gt 20 ]] && echo "  ... (truncated)"
            else
                [[ -r "${stem}.args" ]] && echo "  Args: $(cat "${stem}.args")"
                [[ -r "${stem}.in" ]] && echo "  Input: $(cat "${stem}.in" | head -5)"
                echo "  --- Program 1 ---"
                cat "$tmp1" | head -10 | sed 's/^/    /'
                echo "  --- Program 2 ---"
                cat "$tmp2" | head -10 | sed 's/^/    /'
            fi
            if $leak_p1; then
                echo -e "  ${RED}☠️  Memory leak in program1${NC}"
            fi
            if $leak_p2; then
                echo -e "  ${RED}☠️  Memory leak in program2${NC}"
            fi
        fi
    fi
    
    # Return codes for aggregation
    echo "RESULT:$([[ $passed == true ]] && echo PASS || echo FAIL)" >> /tmp/compareSuite_results_$$
    $leak_p1 && echo "LEAK_P1:$stem" >> /tmp/compareSuite_results_$$
    $leak_p2 && echo "LEAK_P2:$stem" >> /tmp/compareSuite_results_$$
    
    # Cleanup temp files for this test
    rm -f "$tmp1" "$tmp2" "$val1" "$val2" 2>/dev/null
}

# ============================================================================
# PARALLEL EXECUTION
# ============================================================================

run_parallel_tests() {
    local suite_file="$1"
    local program1="$2"
    local program2="$3"
    
    local total_tests=0
    local active_jobs=0
    
    # Count total tests first
    while read -r stem || [[ -n "$stem" ]]; do
        [[ -z "$stem" || "$stem" =~ ^# ]] && continue
        ((total_tests++))
    done < "$suite_file"
    
    echo "=== Running $total_tests tests ($([[ $PARALLEL_JOBS -gt 1 ]] && echo "parallel: $PARALLEL_JOBS jobs" || echo "sequential")) ==="
    echo
    
    local test_num=0
    local stem=""
    
    while read -r stem || [[ -n "$stem" ]]; do
        # Skip empty lines and comments
        [[ -z "$stem" || "$stem" =~ ^# ]] && continue
        
        ((test_num++))
        
        # Wait if we've hit the parallel limit
        if [[ $PARALLEL_JOBS -gt 1 && $active_jobs -ge $PARALLEL_JOBS ]]; then
            wait -n 2>/dev/null || true
            ((active_jobs--))
        fi
        
        if [[ $PARALLEL_JOBS -gt 1 ]]; then
            # Run in background
            run_single_test "$stem" "$program1" "$program2" "$test_num" "$total_tests" &
            BACKGROUND_PIDS+=($!)
            ((active_jobs++))
        else
            # Sequential execution
            run_single_test "$stem" "$program1" "$program2" "$test_num" "$total_tests"
        fi
    done < "$suite_file"
    
    # Wait for all remaining background jobs
    wait
}

# ============================================================================
# SUMMARY
# ============================================================================

print_summary() {
    local program1="$1"
    local program2="$2"
    local total_tests="$3"
    
    # Read results from temp file
    local results_file="/tmp/compareSuite_results_$$"
    local passed=0
    local failed=0
    local leak_p1=0
    local leak_p2=0
    declare -a leak_tests_p1=()
    declare -a leak_tests_p2=()
    declare -a failed_tests=()
    
    if [[ -f "$results_file" ]]; then
        while IFS= read -r line; do
            case "$line" in
                RESULT:PASS) ((passed++)) ;;
                RESULT:FAIL) 
                    ((failed++))
                    failed_tests+=("${line#RESULT:FAIL:}")
                    ;;
                LEAK_P1:*) leak_tests_p1+=("${line#LEAK_P1:}"); ((leak_p1++)) ;;
                LEAK_P2:*) leak_tests_p2+=("${line#LEAK_P2:}"); ((leak_p2++)) ;;
            esac
        done < "$results_file"
        rm -f "$results_file"
    fi
    
    if $JSON_OUTPUT; then
        cat <<EOF

{
  "summary": {
    "total": $total_tests,
    "passed": $passed,
    "failed": $failed,
    "leak_p1_count": $leak_p1,
    "leak_p2_count": $leak_p2
  },
  "program1": "$program1",
  "program2": "$program2"
}
EOF
    else
        echo "========================================"
        echo "           TEST SUMMARY"
        echo "========================================"
        echo "Total tests:  $total_tests"
        echo -e "Passed:       ${GREEN}$passed${NC}"
        echo -e "Failed:       ${RED}$failed${NC}"
        echo
        echo "========================================"
        echo "        MEMORY LEAK SUMMARY"
        echo "========================================"
        echo "$program1 leaks: $leak_p1"
        if [[ $leak_p1 -gt 0 ]]; then
            for test in "${leak_tests_p1[@]}"; do
                echo "  - $test"
            done
        fi
        echo
        echo "$program2 leaks: $leak_p2"
        if [[ $leak_p2 -gt 0 ]]; then
            for test in "${leak_tests_p2[@]}"; do
                echo "  - $test"
            done
        fi
        echo
        
        if [[ $failed -gt 0 ]]; then
            echo -e "========================================"
            echo -e "        ${RED}FAILED TESTS${NC}"
            echo "========================================"
            for test in "${failed_tests[@]}"; do
                echo "  - $test"
            done
            echo
        fi
        
        echo -e "$([[ $failed -eq 0 ]] && echo "${GREEN}All tests passed!${NC}" || echo "${RED}Some tests failed${NC}")"
    fi
    
    # Return appropriate exit code
    [[ $failed -eq 0 ]]
}

# ============================================================================
# MAIN
# ============================================================================

main() {
    POSITIONAL=()
    parse_args "$@"
    validate_environment
    
    local suite_file="${POSITIONAL[0]}"
    local program1="${POSITIONAL[1]}"
    local program2="${POSITIONAL[2]}"
    
    # Initialize results file
    > /tmp/compareSuite_results_$$
    
    run_parallel_tests "$suite_file" "$program1" "$program2"
    local success=$?
    
    # Count total for summary
    local total_tests=0
    while read -r stem || [[ -n "$stem" ]]; do
        [[ -z "$stem" || "$stem" =~ ^# ]] && continue
        ((total_tests++))
    done < "$suite_file"
    
    print_summary "$program1" "$program2" "$total_tests"
    local summary_success=$?
    
    # Exit with failure if any tests failed
    $summary_success || exit 1
}

main "$@"
