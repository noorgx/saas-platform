//! Pure routing of an outbox event to a read-model change. Unit-tested so the projector's behaviour is
//! pinned without a database.
#[derive(Debug, PartialEq)]
pub enum Projection {
    /// A metered ingest: increment the tenant's usage for the period.
    Usage { period: String },
    /// An audit-worthy change: append to the audit log.
    Audit,
    /// Nothing to project.
    Ignore,
}

pub fn route(event_type: &str, payload: &serde_json::Value) -> Projection {
    match event_type {
        "event.ingested" => Projection::Usage {
            period: payload["period"].as_str().unwrap_or("").to_string(),
        },
        t if t.starts_with("tenant.")
            || t.starts_with("apikey.")
            || t.starts_with("plan.")
            || t.starts_with("user.") =>
        {
            Projection::Audit
        }
        _ => Projection::Ignore,
    }
}

/// Sums usage increments per (tenant, period) for a batch of routed events, so a batch of N metered events
/// becomes one upsert per tenant and period instead of N. Returns the usage sums and the audit indexes.
pub fn aggregate<T: Clone + Ord>(routed: &[(T, Projection)]) -> (Vec<(T, String, i64)>, Vec<usize>) {
    let mut usage: std::collections::BTreeMap<(T, String), i64> = std::collections::BTreeMap::new();
    let mut audit = Vec::new();
    for (i, (tenant, p)) in routed.iter().enumerate() {
        match p {
            Projection::Usage { period } => *usage.entry((tenant.clone(), period.clone())).or_insert(0) += 1,
            Projection::Audit => audit.push(i),
            Projection::Ignore => {}
        }
    }
    (usage.into_iter().map(|((t, p), n)| (t, p, n)).collect(), audit)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn routes_by_type() {
        assert_eq!(
            route("event.ingested", &json!({"period": "2026-12"})),
            Projection::Usage {
                period: "2026-12".into()
            }
        );
        assert_eq!(route("apikey.created", &json!({})), Projection::Audit);
        assert_eq!(route("tenant.created", &json!({})), Projection::Audit);
        assert_eq!(route("something.else", &json!({})), Projection::Ignore);
    }

    #[test]
    fn aggregates_usage_per_tenant_and_period() {
        let routed = vec![
            ("a", Projection::Usage { period: "2026-12".into() }),
            ("a", Projection::Usage { period: "2026-12".into() }),
            ("b", Projection::Usage { period: "2026-12".into() }),
            ("a", Projection::Audit),
            ("a", Projection::Ignore),
            ("a", Projection::Usage { period: "2027-01".into() }),
        ];
        let (usage, audit) = aggregate(&routed);
        assert_eq!(
            usage,
            vec![("a", "2026-12".to_string(), 2), ("a", "2027-01".to_string(), 1), ("b", "2026-12".to_string(), 1)]
        );
        assert_eq!(audit, vec![3]);
    }
}
