#!/usr/bin/env bash
# gemini-image-ref.sh — Call Gemini 3 Pro Image Preview to generate an image.
#
# Usage:
#   gemini-image-ref.sh "<prompt>" "<aspect_ratio>" "<output_path>" [<reference_image_path>]
#
# Arguments:
#   prompt              — text prompt for image generation
#   aspect_ratio        — e.g. "1:1", "9:16", "16:9", "4:3", "3:4"
#   output_path         — where to save the generated .png
#   reference_image_path — (optional) local image to attach as visual reference
#
# Required env:
#   GEMINI_API_KEY

set -euo pipefail

PROMPT="${1:?Usage: gemini-image-ref.sh <prompt> <aspect_ratio> <output_path> [ref_image]}"
ASPECT="${2:?aspect_ratio required}"
OUTPUT="${3:?output_path required}"
REF_IMAGE="${4:-}"

: "${GEMINI_API_KEY:?GEMINI_API_KEY environment variable is not set}"

ENDPOINT="https://generativelanguage.googleapis.com/v1beta/models/gemini-3-pro-image-preview:generateContent?key=${GEMINI_API_KEY}"

TMPDIR_SELF=$(mktemp -d)
trap 'rm -rf "$TMPDIR_SELF"' EXIT

JSON_FILE="$TMPDIR_SELF/payload.json"
RESP_FILE="$TMPDIR_SELF/response.json"

# ---------------------------------------------------------------------------
# Build the JSON payload with Perl (safe quoting, works on Git Bash/Linux/Mac)
# ---------------------------------------------------------------------------
perl - "$PROMPT" "$ASPECT" "$REF_IMAGE" "$JSON_FILE" <<'PERL'
use strict;
use warnings;
use JSON::PP;
use MIME::Base64;

my ($prompt, $aspect, $ref_image, $out_file) = @ARGV;

my @parts = ({ text => $prompt });

if (defined $ref_image && length $ref_image && -f $ref_image) {
    open(my $fh, '<:raw', $ref_image) or die "Cannot open reference image '$ref_image': $!\n";
    local $/;
    my $raw = <$fh>;
    close $fh;

    my $b64 = encode_base64($raw, '');  # no line breaks

    my $mime = do {
        if    ($ref_image =~ /\.png$/i)  { 'image/png'  }
        elsif ($ref_image =~ /\.webp$/i) { 'image/webp' }
        elsif ($ref_image =~ /\.gif$/i)  { 'image/gif'  }
        else                             { 'image/jpeg' }
    };

    push @parts, {
        inline_data => {
            mime_type => $mime,
            data      => $b64,
        }
    };
}

my $payload = {
    contents => [{
        parts => \@parts,
    }],
    generationConfig => {
        responseModalities => ['IMAGE'],
        imageConfig        => { aspectRatio => $aspect },
    },
};

open(my $ofh, '>', $out_file) or die "Cannot write payload to '$out_file': $!\n";
print $ofh JSON::PP->new->utf8->canonical->encode($payload);
close $ofh;

print STDERR "Payload written (${\(-s $out_file)} bytes)\n";
PERL

# ---------------------------------------------------------------------------
# Call the API
# ---------------------------------------------------------------------------
HTTP_STATUS=$(curl -s -w "%{http_code}" -o "$RESP_FILE" \
    -X POST "$ENDPOINT" \
    -H "Content-Type: application/json" \
    -d @"$JSON_FILE")

if [ "$HTTP_STATUS" -eq 500 ]; then
    echo "HTTP 500 from Gemini API — caller should retry." >&2
    exit 2   # distinct exit code so the skill can collect retries
fi

if [ "$HTTP_STATUS" -ne 200 ]; then
    echo "ERROR: HTTP $HTTP_STATUS from Gemini API" >&2
    cat "$RESP_FILE" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Decode the image from the response with Perl
# ---------------------------------------------------------------------------
mkdir -p "$(dirname "$OUTPUT")"

perl - "$RESP_FILE" "$OUTPUT" <<'PERL'
use strict;
use warnings;
use JSON::PP;
use MIME::Base64;

my ($resp_file, $out_path) = @ARGV;

open(my $fh, '<:raw', $resp_file) or die "Cannot read response: $!\n";
local $/;
my $json_text = <$fh>;
close $fh;

my $data = eval { JSON::PP->new->decode($json_text) };
if ($@) {
    die "Failed to parse API response as JSON: $@\nRaw: $json_text\n";
}

# Surface API-level errors
if (my $err = $data->{error}) {
    die "Gemini API error ($err->{code}): $err->{message}\n";
}

my $candidates = $data->{candidates} // [];
die "No candidates in response.\nRaw: $json_text\n" unless @$candidates;

my $parts = $candidates->[0]{content}{parts} // [];
for my $part (@$parts) {
    if (my $id = $part->{inlineData}) {
        open(my $ofh, '>:raw', $out_path) or die "Cannot write output '$out_path': $!\n";
        print $ofh decode_base64($id->{data});
        close $ofh;
        my $size = -s $out_path;
        print "Saved: $out_path ($size bytes)\n";
        exit 0;
    }
}

die "No inlineData image part found in response.\nRaw: $json_text\n";
PERL
