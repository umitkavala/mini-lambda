//go:build infra

package infra

import (
	"fmt"
	"maps"
	"slices"
	"strings"
	"testing"
)

const (
	account = "123456789012"
	ssm     = "arn:aws:ssm:eu-north-1:" + account + ":"
	logs    = "arn:aws:logs:eu-north-1:" + account + ":log-group:/mini-lambda/"
	repo    = "arn:aws:ecr:eu-north-1:" + account + ":repository/mini-lambda"
	server  = "arn:aws:ec2:eu-north-1:" + account + ":instance/i-0123456789abcdef0"

	// This repository uses GitHub's immutable subjects, which include IDs.
	subject = "repo:umitkavala@3861934/mini-lambda@1510278845:"

	ownSession = " if StringEquals ssm:resourceTag/aws:ssmmessages:session-id=${aws:userid}"
)

// Everything each role may do, as "action on resource if condition".
// Granting anything more, or anything less, fails the test.
var permissions = map[string]map[string][]string{
	"shared": {
		"mini-lambda-build": {
			"ecr:GetAuthorizationToken on *",
			"ecr:BatchCheckLayerAvailability on " + repo,
			"ecr:BatchGetImage on " + repo,
			"ecr:CompleteLayerUpload on " + repo,
			"ecr:InitiateLayerUpload on " + repo,
			"ecr:PutImage on " + repo,
			"ecr:UploadLayerPart on " + repo,
		},
		"mini-lambda-agent-read": {
			"logs:DescribeLogStreams on " + logs + "*",
			"logs:FilterLogEvents on " + logs + "*",
			"logs:GetLogEvents on " + logs + "*",
			"logs:StartQuery on " + logs + "*",
			"logs:GetQueryResults on *",
			"cloudwatch:GetMetricData on *",
			"cloudwatch:GetMetricStatistics on *",
			"cloudwatch:ListMetrics on *",
		},
	},
	"acc": {
		"mini-lambda-acc-deploy": {
			"ssm:SendCommand on " + ssm + "document/mini-lambda-acc-deploy",
			"ssm:SendCommand on " + server,
			"ssm:GetCommandInvocation on *",
			"ssm:StartSession on " + ssm + "document/mini-lambda-acc-tunnel",
			// Without this condition, the default shell document is allowed too.
			"ssm:StartSession on " + server + " if BoolIfExists ssm:SessionDocumentAccessCheck=true",
			"ssm:TerminateSession on " + ssm + "session/*" + ownSession,
			"ssmmessages:OpenDataChannel on " + ssm + "session/*" + ownSession,
			"ec2:StartInstances on " + server,
		},
		"mini-lambda-acc-instance":  instancePermissions("acc"),
		"mini-lambda-acc-scheduler": {"ec2:StopInstances on " + server},
	},
	"prod": {
		"mini-lambda-prod-deploy": {
			"ssm:SendCommand on " + ssm + "document/mini-lambda-prod-deploy",
			"ssm:SendCommand on " + server,
			"ssm:GetCommandInvocation on *",
		},
		"mini-lambda-prod-instance": instancePermissions("prod"),
	},
}

func instancePermissions(env string) []string {
	return []string{
		"ssm:UpdateInstanceInformation on *",
		"ssmmessages:CreateControlChannel on *",
		"ssmmessages:CreateDataChannel on *",
		"ssmmessages:OpenControlChannel on *",
		"ssmmessages:OpenDataChannel on *",
		"ec2messages:AcknowledgeMessage on *",
		"ec2messages:DeleteMessage on *",
		"ec2messages:FailMessage on *",
		"ec2messages:GetEndpoint on *",
		"ec2messages:GetMessages on *",
		"ec2messages:SendReply on *",
		"ecr:GetAuthorizationToken on *",
		"ecr:BatchGetImage on " + repo,
		"ecr:GetDownloadUrlForLayer on " + repo,
		"logs:CreateLogStream on " + logs + env + "/service:*",
		"logs:PutLogEvents on " + logs + env + "/service:*",
	}
}

// Who may use each role, as "action by principal if condition".
var trust = map[string]map[string][]string{
	"shared": {
		"mini-lambda-build":      {github("ref:refs/heads/main")},
		"mini-lambda-agent-read": {"sts:AssumeRole by AWS=arn:aws:iam::" + account + ":user/example"},
	},
	"acc": {
		"mini-lambda-acc-deploy":   {github("environment:acc")},
		"mini-lambda-acc-instance": {"sts:AssumeRole by Service=ec2.amazonaws.com"},
		"mini-lambda-acc-scheduler": {
			"sts:AssumeRole by Service=scheduler.amazonaws.com if StringEquals aws:SourceAccount=" + account,
		},
	},
	"prod": {
		"mini-lambda-prod-deploy":   {github("environment:prod")},
		"mini-lambda-prod-instance": {"sts:AssumeRole by Service=ec2.amazonaws.com"},
	},
}

func github(claim string) string {
	const host = "token.actions.githubusercontent.com"
	return "sts:AssumeRoleWithWebIdentity by Federated=arn:aws:iam::" + account + ":oidc-provider/" + host +
		" if StringEquals " + host + ":aud=sts.amazonaws.com" +
		" if StringEquals " + host + ":sub=" + subject + claim
}

func TestRolesHaveExactlyTheReviewedPermissions(t *testing.T) {
	eachStack(t, stacks, func(t *testing.T, name string, s stack) {
		got := map[string][]string{}
		for _, r := range s.ofType("aws_iam_role_policy") {
			role := r.str("role")
			got[role] = append(got[role], grants(t, r.str("policy"))...)
		}
		compare(t, got, permissions[name])
	})
}

func TestRolesTrustExactlyTheReviewedPrincipals(t *testing.T) {
	eachStack(t, stacks, func(t *testing.T, name string, s stack) {
		got := map[string][]string{}
		for _, r := range s.ofType("aws_iam_role") {
			got[r.str("name")] = grants(t, r.str("assume_role_policy"))
		}
		compare(t, got, trust[name])
	})
}

func compare(t *testing.T, got, want map[string][]string) {
	t.Helper()
	roles := slices.Collect(maps.Keys(want))
	for role := range got {
		if _, ok := want[role]; !ok {
			t.Errorf("%s: role was not reviewed", role)
		}
	}
	for _, role := range roles {
		for _, line := range without(got[role], want[role]) {
			t.Errorf("%s: not reviewed: %s", role, line)
		}
		for _, line := range without(want[role], got[role]) {
			t.Errorf("%s: missing: %s", role, line)
		}
	}
}

func without(lines, remove []string) []string {
	return slices.DeleteFunc(slices.Clone(lines), func(line string) bool {
		return slices.Contains(remove, line)
	})
}

// grants turns a policy into one line for each action and resource or principal.
func grants(t *testing.T, policy string) []string {
	t.Helper()
	var doc struct{ Statement []map[string]any }
	decode(t, policy, &doc)
	var out []string
	for _, st := range doc.Statement {
		for _, action := range list(st["Action"]) {
			for _, target := range targets(st) {
				out = append(out, unusual(st)+action+target+conditions(st["Condition"]))
			}
		}
	}
	return out
}

func targets(st map[string]any) []string {
	word, items := " on ", list(st["Resource"])
	if principal, ok := st["Principal"]; ok {
		word, items = " by ", pairs(principal)
	}
	out := make([]string, len(items))
	for i, item := range items {
		out[i] = word + item
	}
	return out
}

// unusual marks statements that no reviewed line describes, so they never match.
func unusual(st map[string]any) string {
	var out strings.Builder
	if st["Effect"] != "Allow" {
		fmt.Fprintf(&out, "Effect=%v ", st["Effect"])
	}
	for _, key := range []string{"NotAction", "NotResource", "NotPrincipal"} {
		if v, ok := st[key]; ok {
			fmt.Fprintf(&out, "%s=%v ", key, v)
		}
	}
	return out.String()
}

func conditions(v any) string {
	operators, _ := v.(map[string]any) // No condition gives an empty map.
	var out strings.Builder
	for _, op := range slices.Sorted(maps.Keys(operators)) {
		for _, pair := range pairs(operators[op]) {
			out.WriteString(" if " + op + " " + pair)
		}
	}
	return out.String()
}

func pairs(v any) []string {
	values, ok := v.(map[string]any)
	if !ok {
		return list(v)
	}
	var out []string
	for _, key := range slices.Sorted(maps.Keys(values)) {
		out = append(out, key+"="+strings.Join(list(values[key]), "|"))
	}
	return out
}

func list(v any) []string {
	items, ok := v.([]any)
	if !ok {
		return []string{fmt.Sprint(v)}
	}
	out := make([]string, len(items))
	for i, item := range items {
		out[i] = fmt.Sprint(item)
	}
	return out
}
